import Foundation
import Observation

/// Full app backup (history, episode progress, dubs, settings, optional login token),
/// saved to a shared user-picked folder (or Documents/Backups by default), Aidoku-style.
@MainActor
@Observable
final class BackupManager {
    static let shared = BackupManager()

    struct Payload: Codable {
        var version: Int = 1
        var createdAt: Date = Date()
        var history: [HistoryEntry]
        var progress: [Int: EpisodeProgress]
        var teams: [String: TeamChoice]
        var favoriteTeams: [Int]
        /// The starred dub and its name (2.33+).
        var favoriteTeam: Int?
        var favoriteTeamName: String?
        var prefs: [String: AnyCodable]?
        var token: Token?
        var userId: Int?
        var username: String?
        var skips: [String: [SkipSegment]]?
        var malIds: [String: Int]?
    }

    struct Entry: Identifiable, Hashable {
        let url: URL
        let name: String
        let date: Date
        let size: Int64
        var id: URL { url }
    }

    private(set) var items: [Entry] = []
    private(set) var folderName: String = "На iPhone / AnimeLib / Backups"
    private(set) var isCustomFolder: Bool = false

    private static let bookmarkKey = "backupFolderBookmark"
    private static let prefKeys = [
        Prefs.Key.apiHost,
        Prefs.Key.site,
        Prefs.Key.quality,
        Prefs.Key.skipOpening,
        Prefs.Key.skipEnding,
        Prefs.Key.detectSkips,
        Prefs.Key.detectSkipsCellular,
        Prefs.Key.autoNext,
        Prefs.Key.markViewed,
        Prefs.Key.pip,
        Prefs.Key.startTab,
        Prefs.Key.feedAdult,
        Prefs.Key.kikuScrobble,
        SmartCache.Key.enabled,
        SmartCache.Key.cellular,
        SmartCache.Key.limitGB,
        SmartCache.Key.ahead,
        AutoBackup.enabledKey,
        AutoBackup.periodKey,
        AutoBackup.keepKey,
    ]

    private init() {
        refreshFolderMeta()
        reload()
    }

    static var defaultFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func setFolder(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
        refreshFolderMeta()
        reload()
        log("Папка бэкапов: \(url.lastPathComponent)")
    }

    func resetFolder() {
        UserDefaults.standard.removeObject(forKey: Self.bookmarkKey)
        refreshFolderMeta()
        reload()
    }

    private func resolveCustomFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: Self.bookmarkKey)
            }
        }
        return url
    }

    private func refreshFolderMeta() {
        if let custom = resolveCustomFolder() {
            isCustomFolder = true
            folderName = custom.lastPathComponent
        } else {
            isCustomFolder = false
            folderName = "На iPhone / AnimeLib / Backups"
        }
    }

    private func withActiveFolder<T>(_ body: (URL) throws -> T) rethrows -> T {
        if let custom = resolveCustomFolder() {
            let accessing = custom.startAccessingSecurityScopedResource()
            defer { if accessing { custom.stopAccessingSecurityScopedResource() } }
            return try body(custom)
        }
        return try body(Self.defaultFolder)
    }

    func reload() {
        refreshFolderMeta()
        items = withActiveFolder { dir in
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
            guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                return []
            }
            return urls.compactMap { url -> Entry? in
                guard url.pathExtension.lowercased() == "json",
                      let vals = try? url.resourceValues(forKeys: Set(keys)),
                      vals.isRegularFile == true else { return nil }
                return Entry(
                    url: url,
                    name: url.deletingPathExtension().lastPathComponent,
                    date: vals.contentModificationDate ?? Date.distantPast,
                    size: Int64(vals.fileSize ?? 0)
                )
            }
            .sorted { $0.date > $1.date }
        }
    }

    func makePayload(includeAuth: Bool) -> Payload {
        let store = Store.shared
        let defaults = UserDefaults.standard
        var prefs: [String: AnyCodable] = [:]
        for k in Self.prefKeys {
            if let v = defaults.object(forKey: k), let wrapped = AnyCodable(v) {
                prefs[k] = wrapped
            }
        }
        let skips: [String: [SkipSegment]]? = SkipDetector.loadJSON("skips.json")
        let malIds: [String: Int]? = SkipDetector.loadJSON("malids.json")
        return Payload(
            history: store.history,
            progress: store.progress,
            teams: store.teams,
            favoriteTeams: store.favoriteTeams,
            favoriteTeam: store.favoriteTeam,
            favoriteTeamName: store.favoriteTeam.flatMap { store.teamNames[$0] },
            prefs: prefs,
            token: includeAuth ? Auth.shared.token : nil,
            userId: includeAuth ? Auth.shared.userId : nil,
            username: includeAuth ? Auth.shared.username : nil,
            skips: skips,
            malIds: malIds
        )
    }

    /// Made by itself once a day, week or month (Settings → Резервные
    /// копии), when the app opens or comes back; the last ten such copies
    /// are kept, the ones made by hand are never touched.
    func autoBackupIfDue() {
        guard AutoBackup.enabled else { return }
        let last = UserDefaults.standard.object(forKey: AutoBackup.lastKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Double(AutoBackup.periodDays) * 86_400 - 600 else { return }
        // Nothing changed since the last copy: no new one with the same in it.
        let fingerprint = contentFingerprint()
        if let fingerprint, fingerprint == UserDefaults.standard.string(forKey: AutoBackup.fingerprintKey) {
            UserDefaults.standard.set(Date(), forKey: AutoBackup.lastKey)
            log("Автобэкап: с прошлой копии ничего не изменилось, новую не делаю")
            return
        }
        do {
            try createBackup(includeAuth: true, prefix: "AnimeLib_auto_")
            UserDefaults.standard.set(Date(), forKey: AutoBackup.lastKey)
            UserDefaults.standard.set(fingerprint, forKey: AutoBackup.fingerprintKey)
            pruneAuto()
        } catch {
            log("Автобэкап не удался: \(error.localizedDescription)")
        }
    }

    /// Only the last automatic copies are kept, as many as set.
    func pruneAuto() {
        let autos = items.filter { $0.name.hasPrefix("AnimeLib_auto_") }
        for old in autos.dropFirst(AutoBackup.keep) { delete(old) }
    }

    /// The copy's content without its date, to tell whether anything changed.
    private func contentFingerprint() -> String? {
        var p = makePayload(includeAuth: true)
        p.createdAt = .distantPast
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(p) else { return nil }
        var h: UInt64 = 14_695_981_039_346_656_037
        for b in data { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        return String(h, radix: 16) + "-\(data.count)"
    }

    @discardableResult
    func createBackup(includeAuth: Bool = true, prefix: String = "AnimeLib_") throws -> Entry {
        let payload = makePayload(includeAuth: includeAuth)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(payload)

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let fileName = "\(prefix)\(fmt.string(from: Date())).json"

        let target: URL = try withActiveFolder { dir in
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(fileName)
            try data.write(to: url, options: .atomic)
            return url
        }
        reload()
        log("Бэкап создан: \(fileName) (\(data.count / 1024) КБ)")
        return items.first { $0.url == target } ?? Entry(url: target, name: fileName, date: Date(), size: Int64(data.count))
    }

    func restore(from url: URL) throws {
        let accessingFolder = resolveCustomFolder()?.startAccessingSecurityScopedResource() ?? false
        defer { if accessingFolder { resolveCustomFolder()?.stopAccessingSecurityScopedResource() } }
        let accessingFile = url.startAccessingSecurityScopedResource()
        defer { if accessingFile { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let p = try dec.decode(Payload.self, from: data)

        Store.shared.restore(history: p.history, progress: p.progress, teams: p.teams, favoriteTeams: p.favoriteTeams)
        if let fav = p.favoriteTeam { Store.shared.restoreFavorite(fav, name: p.favoriteTeamName) }
        if let prefs = p.prefs {
            let defaults = UserDefaults.standard
            for (k, v) in prefs {
                defaults.set(v.raw, forKey: k)
            }
        }
        if p.token != nil || p.userId != nil || p.username != nil {
            Auth.shared.restoreSession(token: p.token, userId: p.userId, username: p.username)
        }
        if let skips = p.skips, !skips.isEmpty {
            var merged: [String: [SkipSegment]] = SkipDetector.loadJSON("skips.json") ?? [:]
            for (k, v) in skips { merged[k] = v }
            SkipDetector.saveJSON(merged, "skips.json")
        }
        if let malIds = p.malIds, !malIds.isEmpty {
            var merged: [String: Int] = SkipDetector.loadJSON("malids.json") ?? [:]
            for (k, v) in malIds { merged[k] = v }
            SkipDetector.saveJSON(merged, "malids.json")
        }
        log("Бэкап восстановлен: \(url.lastPathComponent) (история: \(p.history.count), прогресс: \(p.progress.count))")
    }

    func delete(_ entry: Entry) {
        withActiveFolder { _ in
            try? FileManager.default.removeItem(at: entry.url)
        }
        reload()
    }
}

enum AnyCodable: Codable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init?(_ any: Any) {
        switch any {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else if n.doubleValue.rounded() == n.doubleValue, let i = Int(exactly: n) {
                self = .int(i)
            } else {
                self = .double(n.doubleValue)
            }
        case let s as String:
            self = .string(s)
        default:
            return nil
        }
    }

    var raw: Any {
        switch self {
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let i = try? c.decode(Int.self) { self = .int(i); return }
        if let d = try? c.decode(Double.self) { self = .double(d); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported pref type")
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        }
    }
}

/// Automatic backups: on by default, once a day unless set otherwise.
enum AutoBackup {
    static let enabledKey = "autoBackup"
    static let periodKey = "autoBackupDays"
    static let lastKey = "autoBackupLast"
    static let keepKey = "autoBackupKeep"
    static let fingerprintKey = "autoBackupFingerprint"
    /// How many automatic copies are kept (10 unless set).
    static var keep: Int { UserDefaults.standard.object(forKey: keepKey) as? Int ?? 10 }
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    /// 1, 7 or 30.
    static var periodDays: Int { UserDefaults.standard.object(forKey: periodKey) as? Int ?? 1 }
}
