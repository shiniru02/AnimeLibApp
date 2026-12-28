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
                        at time: Double, seed: (String) -> Double?) -> [String: SyncItem] {
        var out: [String: SyncItem] = [:]
        for (key, v) in now where ledger[key]?.v != v {
            // Later than what it replaces, even with a clock that is behind.
            out[key] = SyncItem(v: v, at: seed(key) ?? max(time, (ledger[key]?.at ?? 0) + 0.001))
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
            case .settings: ["pref:", "order:", "list:", "search", "kiku:"]
            case .dubs: ["star", "recent", "team:"]
            case .skips: ["skip:", "mal:", "end:", "fix:"]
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
        // The first look of this version: what 2.50 did not carry is no news.
        let catchingUp = kinds.contains(.settings) && ledger[Self.seeded] == nil
        let new = ItemMerge.changes(now, since: ledger, kinds: kinds.flatMap(\.prefixes), lasting: Kind.skips.prefixes, at: time) {
            !started || (catchingUp && Self.isNew($0)) ? seed($0) : nil
        }
        dirty = []
        let first = !started
        started = true
        if catchingUp { ledger[Self.seeded] = SyncItem(v: "1", at: 0) }
        guard !new.isEmpty || first else {
            if catchingUp { save() }
            return false
        }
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
        if Kind.settings.prefixes.contains(where: key.hasPrefix) { return true }
        return key == "recent" || (Kind.skips.prefixes + ["team:", "star:"]).contains(where: key.hasPrefix)
    }

    /// In the ledger once the settings added in 2.51 were looked at. Other
    /// devices leave it alone.
    private static let seeded = "sync:2.51"
    private static func isNew(_ key: String) -> Bool {
        ["order:", "list:", "search", "kiku:"].contains(where: key.hasPrefix)
            || ["pref:" + Prefs.Key.deleteWatchedDownloads, "pref:" + NameTranslator.key, "pref:" + AutoBackup.signInKey].contains(key)
    }

    #if DEBUG
    /// For a test: as if this were the first start of 2.51.
    func forgetCatchingUp() { ledger[Self.seeded] = nil }
    #endif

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
            out.merge(readLists(kept)) { $1 }
        case .dubs:
            out = Store.shared.dubItems()
        case .skips:
            let skips: [String: [SkipSegment]] = SkipDetector.loadJSON("skips.json") ?? [:]
            for (k, v) in skips { out["skip:" + k] = json(v) }
            let mal: [String: Int] = SkipDetector.loadJSON("malids.json") ?? [:]
            for (k, v) in mal { out["mal:" + k] = json(v) }
            for (k, v) in SiteSync.shared.endings { out["end:own:" + k] = json(v) }
            out.merge(SkipFixes.shared.items()) { $1 }
        }
        return out
    }

    /// A setting from another device or a saved version; nil: as at first.
    static func setPref(_ key: String, _ value: Any?) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        if key == Prefs.Key.pip { PiPManager.shared.updateSource() }
        // It keeps the switch itself.
        if key == NameTranslator.key { NameTranslator.shared.enabled = value as? Bool ?? false }
    }

    /// The choices kept as lists: each title's episode order, the library's
    /// lists (order, hidden), recent searches, titles linked in Kiku.
    static func readLists(_ kept: [String: Any] = UserDefaults.standard.dictionaryRepresentation()) -> [String: String] {
        var out: [String: String] = [:]
        for (slug, o) in kept[EpisodeOrder.byTitleKey] as? [String: String] ?? [:] { out["order:" + slug] = json(o) }
        if let order = kept[ListFolders.orderKey] as? [Int] { out["list:order"] = json(order) }
        if let hidden = kept[ListFolders.hiddenKey] as? [Int] { out["list:hidden"] = json(hidden.sorted()) }
        if let recent = kept[SearchState.key] as? [String] { out["search"] = json(recent) }
        for (slug, m) in KikuSync.shared.mappings { out["kiku:" + slug] = json(m) }
        return out
    }

    static func writeLists(_ items: [String: String?]) {
        let d = UserDefaults.standard
        var orders = d.dictionary(forKey: EpisodeOrder.byTitleKey) as? [String: String] ?? [:]
        var links: [String: KikuTitleMapping?] = [:]
        for (key, v) in items {
            if key.hasPrefix("order:") {
                orders[String(key.dropFirst(6))] = value(v)
            } else if key == "list:order" {
                ListFolders.order = value(v) ?? []
            } else if key == "list:hidden" {
                ListFolders.hidden = value(v) ?? []
            } else if key == "search" {
                SearchState.shared.take(value(v) ?? [])
            } else if key.hasPrefix("kiku:") {
                links.updateValue(value(v), forKey: String(key.dropFirst(5)))
            }
        }
        if items.keys.contains(where: { $0.hasPrefix("order:") }) { d.set(orders, forKey: EpisodeOrder.byTitleKey) }
        if !links.isEmpty { KikuSync.shared.takeMappings(links) }
    }

    private static func writeApp(_ items: [String: String?]) {
        var skips: [String: [SkipSegment]] = [:], mal: [String: Int] = [:], ends: [String: Double] = [:], dubs: [String: String?] = [:]
        var lists: [String: String?] = [:], fixes: [String: SkipFixes.Fix?] = [:]
        for (key, v) in items {
            if key.hasPrefix("pref:") {
                let k = String(key.dropFirst(5))
                guard BackupManager.prefKeys.contains(k) else { continue }
                let kept: AnyCodable? = value(v)
                if v == nil || kept != nil { setPref(k, kept?.raw) }
            } else if key.hasPrefix("fix:") {
                fixes[String(key.dropFirst(4))] = SkipFixes.decode(v)
            } else if key.hasPrefix("skip:") {
                skips[String(key.dropFirst(5))] = value(v)
            } else if key.hasPrefix("mal:") {
                mal[String(key.dropFirst(4))] = value(v)
            } else if key.hasPrefix("end:own:") {
                ends[String(key.dropFirst(8))] = value(v)
            } else if key.hasPrefix("end:") {
                // Before 2.57.10: could be another dub's.
                continue
            } else if Kind.settings.prefixes.contains(where: key.hasPrefix) {
                lists[key] = v
            } else {
                dubs[key] = v
            }
        }
        if !lists.isEmpty { writeLists(lists) }
        if !dubs.isEmpty { Store.shared.takeDubs(dubs) }
        if !ends.isEmpty { SiteSync.shared.takeEndings(ends) }
        if !fixes.isEmpty { SkipFixes.shared.take(fixes) }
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
