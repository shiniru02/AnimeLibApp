import Foundation

/// One setting, dub or found skip as the devices tell it to each other: its
/// value as JSON (nil: taken away) and when it was changed.
struct SyncItem: Codable, Equatable, Sendable {
    var v: String?
    var at: Double
}

enum ItemMerge {
    /// What changed here since the last look. `seed`: the time of a value
    /// met for the first time, from before the times were kept; it is small,
    /// so any change made since wins over it.
    static func changes(_ now: [String: String], since ledger: [String: SyncItem], kinds: [String], lasting: [String],
                        at time: Double, seed: ((String) -> Double)?) -> [String: SyncItem] {
        var out: [String: SyncItem] = [:]
        for (key, v) in now where ledger[key]?.v != v {
            // Later than what it replaces, even with a clock that is behind.
            out[key] = SyncItem(v: v, at: seed?(key) ?? max(time, (ledger[key]?.at ?? 0) + 0.001))
        }
        // Found skips are only ever added.
        for (key, old) in ledger where old.v != nil && now[key] == nil
            && kinds.contains(where: key.hasPrefix) && !lasting.contains(where: key.hasPrefix) {
            out[key] = SyncItem(v: nil, at: max(time, old.at + 0.001))
        }
        return out
    }

    /// What other devices changed later than it was changed here.
    static func fresher(than ledger: [String: SyncItem], in others: [[String: SyncItem]]) -> [String: SyncItem] {
        var won: [String: SyncItem] = [:]
        for (key, item) in others.joined() {
            if let best = won[key]?.at ?? ledger[key]?.at, item.at <= best { continue }
            won[key] = item
        }
        return won
    }
}

/// Settings, dubs and found skips for the other devices. It looks at what
/// the app keeps, notes what changed and when, and writes in what is fresher
/// elsewhere. The file with the spots and marks (ProgressSync) carries it.
@MainActor
final class SyncItems {
    enum Kind: CaseIterable {
        case settings, dubs, skips
        var prefixes: [String] {
            switch self {
            case .settings: ["pref:"]
            case .dubs: ["star", "recent", "team:"]
            case .skips: ["skip:", "mal:", "end:"]
            }
        }
    }

    static let shared = SyncItems(file: "sync-items.json", read: SyncItems.readApp, write: SyncItems.writeApp, seed: SyncItems.seedApp)

    private(set) var ledger: [String: SyncItem]
    /// Grows with every change made here.
    private(set) var revision = 0
    private var dirty = Set(Kind.allCases)
    private var started: Bool
    private let file: String?
    private let read: (Kind) -> [String: String]
    private let write: ([String: String?]) -> Void
    private let seed: (String) -> Double
    private var observer: NSObjectProtocol?
    private var telling: Task<Void, Never>?

    init(file: String?, read: @escaping (Kind) -> [String: String], write: @escaping ([String: String?]) -> Void,
         seed: @escaping (String) -> Double) {
        self.file = file
        self.read = read
        self.write = write
        self.seed = seed
        let kept: [String: SyncItem]? = file.flatMap { SkipDetector.loadJSON($0) }
        ledger = kept ?? [:]
        started = kept != nil
    }

    /// Follows the settings wherever they are changed.
    func follow() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            Task { @MainActor in SyncItems.shared.changed(.settings) }
        }
        changed(.settings)
    }

    /// Something of this kind may have changed. It goes to the other devices
    /// a moment later, so that a slider being dragged is sent once.
    func changed(_ kind: Kind) {
        dirty.insert(kind)
        guard telling == nil else { return }
        telling = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            telling = nil
            if note() { ProgressSync.shared.push(now: true) }
        }
    }

    /// Dates what changed since the last look. True when something did.
    @discardableResult
    func note(at time: Double = Date().timeIntervalSince1970) -> Bool {
        guard !dirty.isEmpty else { return false }
        var now: [String: String] = [:]
        let kinds = dirty
        for k in kinds { now.merge(read(k)) { $1 } }
        let new = ItemMerge.changes(now, since: ledger, kinds: kinds.flatMap(\.prefixes), lasting: Kind.skips.prefixes,
                                    at: time, seed: started ? nil : seed)
        dirty = []
        let first = !started
        started = true
        guard !new.isEmpty || first else { return false }
        ledger.merge(new) { $1 }
        revision += 1
        save()
        return true
    }

    /// Takes in what is fresher on the other devices. Returns the keys.
    @discardableResult
    func take(_ others: [[String: SyncItem]]) -> [String] {
        // A switch turned this very moment may not have been told of yet.
        dirty.insert(.settings)
        note()
        // A newer version may tell of things this one knows nothing about.
        let won = ItemMerge.fresher(than: ledger, in: others).filter { Self.knows($0.key) }
        guard !won.isEmpty else { return [] }
        let changed = won.filter { ledger[$0.key]?.v != $0.value.v }
        if !changed.isEmpty { write(changed.mapValues(\.v)) }
        // As it reads here now: a value this version keeps differently is
        // not taken for a change made here.
        var now: [String: String] = [:]
        if changed.keys.contains(where: { k in !Kind.skips.prefixes.contains(where: k.hasPrefix) }) {
            for k in [Kind.settings, .dubs] { now.merge(read(k)) { $1 } }
        }
        for (key, item) in won {
            let lasting = Kind.skips.prefixes.contains(where: key.hasPrefix)
            ledger[key] = SyncItem(v: lasting || changed[key] == nil ? item.v : now[key], at: item.at)
        }
        save()
        return changed.keys.sorted()
    }

    private static func knows(_ key: String) -> Bool {
        if key.hasPrefix("pref:") { return BackupManager.prefKeys.contains(String(key.dropFirst(5))) }
        return key == "star" || key == "recent" || (Kind.skips.prefixes + ["team:"]).contains(where: key.hasPrefix)
    }

    private func save() { if let file { SkipDetector.saveJSON(ledger, file) } }

    // MARK: JSON

    static func json<T: Encodable>(_ value: T) -> String? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func value<T: Decodable>(_ json: String?) -> T? {
        json.flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    // MARK: What the app keeps

    private static func readApp(_ kind: Kind) -> [String: String] {
        var out: [String: String] = [:]
        switch kind {
        case .settings:
            // Not what a launch argument says for a test.
            let kept = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
            for k in BackupManager.prefKeys { out["pref:" + k] = kept[k].flatMap(AnyCodable.init).flatMap(json) }
        case .dubs:
            out = Store.shared.dubItems()
        case .skips:
            let skips: [String: [SkipSegment]] = SkipDetector.loadJSON("skips.json") ?? [:]
            for (k, v) in skips { out["skip:" + k] = json(v) }
            let mal: [String: Int] = SkipDetector.loadJSON("malids.json") ?? [:]
            for (k, v) in mal { out["mal:" + k] = json(v) }
            for (k, v) in SiteSync.shared.endings { out["end:" + k] = json(v) }
        }
        return out
    }

    private static func writeApp(_ items: [String: String?]) {
        var skips: [String: [SkipSegment]] = [:], mal: [String: Int] = [:], ends: [String: Double] = [:], dubs: [String: String?] = [:]
        for (key, v) in items {
            if key.hasPrefix("pref:") {
                let k = String(key.dropFirst(5))
                guard BackupManager.prefKeys.contains(k) else { continue }
                if let v { if let kept: AnyCodable = value(v) { UserDefaults.standard.set(kept.raw, forKey: k) } } else {
                    UserDefaults.standard.removeObject(forKey: k)
                }
                if k == Prefs.Key.pip { PiPManager.shared.updateSource() }
            } else if key.hasPrefix("skip:") {
                skips[String(key.dropFirst(5))] = value(v)
            } else if key.hasPrefix("mal:") {
                mal[String(key.dropFirst(4))] = value(v)
            } else if key.hasPrefix("end:") {
                ends[String(key.dropFirst(4))] = value(v)
            } else {
                dubs[key] = v
            }
        }
        if !dubs.isEmpty { Store.shared.takeDubs(dubs) }
        if !ends.isEmpty { SiteSync.shared.takeEndings(ends) }
        if !skips.isEmpty { let s = skips; Task { await SkipDetector.shared.take(s) } }
        if !mal.isEmpty { let m = mal; Task { await OpenSkips.shared.take(m) } }
    }

    /// From before the times were kept: a title's dub is as old as its last
    /// watching, the rest as this device's. Where two devices differ, the
    /// one used last wins.
    private static func seedApp(_ key: String) -> Double {
        let history = Store.shared.history
        let entry = key.hasPrefix("team:") ? history.first { $0.slug == key.dropFirst(5) } : nil
        let own = history.first { $0.device == nil || $0.device == ProgressSync.device }
        return ((entry ?? own)?.updated.timeIntervalSince1970 ?? 0) / 1_000_000
    }
}
