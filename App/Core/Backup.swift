import Foundation
import Observation
import UIKit

/// Full app backup (history, episode progress, dubs, settings, optional login token),
/// saved to the shared folder (iCloud or a picked one), or to Documents/Backups without it.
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
        /// The one starred dub for every title (2.33–2.55): not taken back.
        var favoriteTeam: Int?
        var favoriteTeamName: String?
        /// Each title's starred dub, by slug (2.56+).
        var favoriteDubs: [String: Store.KeptDub]?
        var prefs: [String: AnyCodable]?
        var token: Token?
        var userId: Int?
        var username: String?
        var skips: [String: [SkipSegment]]?
        var malIds: [String: Int]?
        /// Episode orders, the library's lists, searches, Kiku links (2.51+).
        var lists: [String: String]?
    }

    struct Entry: Identifiable, Hashable {
        let url: URL
        let name: String
        let date: Date
        let size: Int64
        var id: URL { url }

        /// «iPhone» for a copy made by itself there, else «Вручную».
        var origin: String {
            let auto = "AnimeLib_auto_"
            guard name.hasPrefix(auto) else { return "Вручную" }
            let device = name.dropFirst(auto.count).prefix { $0.isLetter }
            return device.isEmpty ? "Автоматически" : String(device)
        }
    }

    private(set) var items: [Entry] = []
    private(set) var folderName: String = BackupManager.ownFolderName
    /// A folder picked in the settings instead of the app's own.
    private(set) var isCustomFolder: Bool = false
    private(set) var place = SharedFolder.place
    /// The folder is common to the user's devices.
    private(set) var isShared: Bool = false

    static let prefKeys = [
        Prefs.Key.apiHost,
        Prefs.Key.site,
        Prefs.Key.quality,
        Prefs.Key.skipOpening,
        Prefs.Key.skipEnding,
        Prefs.Key.skipRecap,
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
        AutoBackup.signInKey,
        Prefs.Key.deleteWatchedDownloads,
        NameTranslator.key,
    ]

    /// The folder can be in iCloud, so it is only touched off the main thread.
    @ObservationIgnored private let files = DispatchQueue(label: "backup.files", qos: .userInitiated)

    private init() { reload() }

    nonisolated static var defaultFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static let ownFolderName = "На устройстве / AnimeLib / Backups"

    /// The picked folder becomes the shared one: copies and the watching
    /// spots go to «AnimeLib» inside it.
    func setFolder(_ url: URL) async throws {
        try await files.run { try SharedFolder.choose(url) }
        await load()
        folderChanged()
    }

    func use(_ place: SharedFolder.Place) {
        if place == .cloud { SharedFolder.forget() } else { SharedFolder.use(place) }
        Task {
            await load()
            folderChanged()
        }
    }

    /// «Папка» in the settings: the one picked before, or the app's own.
    func useFolder() { use(SharedFolder.hasPicked ? .folder : .cloud) }

    /// A copy was made or deleted: Google Drive gets the same.
    private func sendToDrive() {
        guard SharedFolder.syncs, SharedFolder.isDrive, GoogleAuth.shared.isConnected, let device = ProgressSync.device else { return }
        Task { if await DriveSync.shared.sync(device: device) { await load() } }
    }

    /// The switch in Settings → Синхронизация was turned on.
    func syncTurnedOn() {
        ProgressSync.shared.folderChanged()
        autoBackupIfDue()
    }

    private func folderChanged() {
        log("Папка копий: \(folderName)")
        ProgressSync.shared.folderChanged()
        UserDefaults.standard.removeObject(forKey: AutoBackup.sharedKey)
        autoBackupIfDue()
    }

    func reload() { Task { await load() } }

    private func load() async {
        let (name, found) = await files.run { () -> (String, [Entry]) in
            let picked = SharedFolder.isPicked
            return SharedFolder.withRoot { root in
                let app = SharedFolder.appFolder(in: root)
                // Copies made before 2.45 lie beside «AnimeLib» in a picked
                // folder, or on the device.
                let old = picked ? root : Self.defaultFolder
                return (SharedFolder.title(of: root), Self.entries(in: app == old ? [app] : [app, old]))
            } ?? (picked ? ("Недоступна, выберите заново", []) : (Self.ownFolderName, Self.entries(in: [Self.defaultFolder])))
        }
        isCustomFolder = SharedFolder.isPicked
        place = SharedFolder.place
        isShared = SharedFolder.isShared
        folderName = name
        items = found
    }

    private nonisolated static func entries(in dirs: [URL]) -> [Entry] {
        dirs.flatMap { SharedFolder.jsonFiles(in: $0) }
            .map {
                let name = $0.url.deletingPathExtension().lastPathComponent
                return Entry(url: $0.url, name: name, date: made(name) ?? $0.date, size: $0.size)
            }
            .sorted { $0.date > $1.date }
    }

    /// When the copy was made, by its name: a file that came from another
    /// device has the date it came.
    nonisolated static func made(_ name: String) -> Date? {
        stamp.date(from: String(name.suffix(19)))
    }

    /// The date at the end of a copy's name.
    private nonisolated static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()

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
            favoriteTeam: nil,
            favoriteTeamName: nil,
            favoriteDubs: store.starredDubs,
            prefs: prefs,
            token: includeAuth ? Auth.shared.token : nil,
            userId: includeAuth ? Auth.shared.userId : nil,
            username: includeAuth ? Auth.shared.username : nil,
            skips: skips,
            malIds: malIds,
            lists: SyncItems.readLists()
        )
    }

    /// Part of the sync: made by itself once a day, when the app opens or
    /// comes back; the last ten such copies are kept, the ones made by hand
    /// are never touched.
    func autoBackupIfDue() {
        guard SharedFolder.syncs, !autoRunning else { return }
        autoRunning = true
        Task {
            defer { autoRunning = false }
            // Asks for the folder first: the first copy goes into a new
            // shared folder at once, not a day later.
            let shared = await files.run { SharedFolder.withRoot { _ in true } ?? false }
            let first = shared && !UserDefaults.standard.bool(forKey: AutoBackup.sharedKey)
            if await autoBackup(evenIfNotDue: first) { UserDefaults.standard.set(shared, forKey: AutoBackup.sharedKey) }
        }
    }

    /// True when a copy was made.
    private func autoBackup(evenIfNotDue first: Bool) async -> Bool {
        let last = UserDefaults.standard.object(forKey: AutoBackup.lastKey) as? Date ?? .distantPast
        guard first || Date().timeIntervalSince(last) >= 86_400 - 600 else { return false }
        // Nothing changed since the last copy: no new one with the same in it.
        let fingerprint = contentFingerprint()
        if !first, let fingerprint, fingerprint == UserDefaults.standard.string(forKey: AutoBackup.fingerprintKey) {
            UserDefaults.standard.set(Date(), forKey: AutoBackup.lastKey)
            log("Автобэкап: с прошлой копии ничего не изменилось, новую не делаю")
            return false
        }
        do {
            try await createBackup(includeAuth: AutoBackup.includesSignIn, prefix: Self.autoPrefix)
            UserDefaults.standard.set(Date(), forKey: AutoBackup.lastKey)
            UserDefaults.standard.set(fingerprint, forKey: AutoBackup.fingerprintKey)
            pruneAuto()
            return true
        } catch {
            log("Автобэкап не удался: \(error.localizedDescription)")
            return false
        }
    }

    @ObservationIgnored private var autoRunning = false

    /// Each device names its automatic copies by itself: in a shared folder
    /// it clears only its own.
    private static var autoPrefix: String {
        "AnimeLib_auto_\(UIDevice.current.model)-\(ProgressSync.device ?? "0")_"
    }

    /// This device's automatic copy, or one from before 2.45 (a date right
    /// after «auto_»).
    nonisolated static func isOwnAuto(_ name: String, prefix: String) -> Bool {
        if name.hasPrefix(prefix) { return true }
        let old = "AnimeLib_auto_"
        return name.hasPrefix(old) && name.dropFirst(old.count).first?.isNumber == true
    }

    /// Only the last automatic copies are kept, as many as set.
    func pruneAuto() {
        let autos = items.filter { Self.isOwnAuto($0.name, prefix: Self.autoPrefix) }
        for old in autos.dropFirst(AutoBackup.keep) { delete(old) }
    }

    /// The copy's content without its date, to tell whether anything changed.
    private func contentFingerprint() -> String? {
        var p = makePayload(includeAuth: AutoBackup.includesSignIn)
        p.createdAt = .distantPast
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(p) else { return nil }
        var h: UInt64 = 14_695_981_039_346_656_037
        for b in data { h = (h ^ UInt64(b)) &* 1_099_511_628_211 }
        return String(h, radix: 16) + "-\(data.count)"
    }

    @discardableResult
    func createBackup(includeAuth: Bool = true, prefix: String = "AnimeLib_") async throws -> Entry {
        let payload = makePayload(includeAuth: includeAuth)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(payload)

        let fileName = "\(prefix)\(Self.stamp.string(from: Date())).json"

        let target: URL = try await files.run {
            let shared: URL? = try SharedFolder.withRoot { root in
                let url = SharedFolder.appFolder(in: root).appendingPathComponent(fileName)
                try SharedFolder.write(data, to: url)
                return url
            }
            if let shared { return shared }
            if SharedFolder.isPicked { throw CocoaError(.fileNoSuchFile) }
            let url = Self.defaultFolder.appendingPathComponent(fileName)
            try data.write(to: url, options: .atomic)
            return url
        }
        await load()
        sendToDrive()
        log("Бэкап создан: \(fileName) (\(data.count / 1024) КБ)")
        return items.first { $0.url == target } ?? Entry(url: target, name: fileName, date: Date(), size: Int64(data.count))
    }

    func restore(from url: URL) async throws {
        let data = try await files.run { () throws -> Data in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            // Inside the shared folder the access comes from the folder itself.
            return try SharedFolder.withRoot { _ in try SharedFolder.read(url) } ?? SharedFolder.read(url)
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let p = try dec.decode(Payload.self, from: data)

        // It changes every device, so there is a way back from it.
        do { try await createBackup(includeAuth: AutoBackup.includesSignIn, prefix: Self.autoPrefix) } catch {
            log("Копия перед восстановлением не сделана: \(error.localizedDescription)")
        }
        Store.shared.restore(history: p.history, progress: p.progress, teams: p.teams, favoriteTeams: p.favoriteTeams)
        if let stars = p.favoriteDubs { Store.shared.restoreFavorites(stars) }
        if let prefs = p.prefs {
            for (k, v) in prefs { SyncItems.setPref(k, v.raw) }
            // What was never touched then is as at first again. Older copies
            // don't know of every setting: the ones they lack stay.
            if p.lists != nil { for k in Self.prefKeys where prefs[k] == nil { SyncItems.setPref(k, nil) } }
        }
        if p.token != nil || p.userId != nil || p.username != nil {
            Auth.shared.restoreSession(token: p.token, userId: p.userId, username: p.username)
        }
        if let skips = p.skips, !skips.isEmpty {
            var merged: [String: [SkipSegment]] = SkipDetector.loadJSON("skips.json") ?? [:]
            // Only what this version of the search found.
            for (k, v) in skips where SkipDetector.isCurrent(k) { merged[k] = v }
            SkipDetector.saveJSON(merged, "skips.json")
        }
        if let malIds = p.malIds, !malIds.isEmpty {
            var merged: [String: Int] = SkipDetector.loadJSON("malids.json") ?? [:]
            for (k, v) in malIds { merged[k] = v }
            SkipDetector.saveJSON(merged, "malids.json")
        }
        if let lists = p.lists { SyncItems.writeLists(Self.back(to: lists, from: SyncItems.readLists())) }
        SyncItems.shared.changed(.settings)
        SyncItems.shared.changed(.skips)
        log("Бэкап восстановлен: \(url.lastPathComponent) (история: \(p.history.count), прогресс: \(p.progress.count))")
    }

    /// The lists as saved; what came since goes.
    nonisolated static func back(to saved: [String: String], from now: [String: String]) -> [String: String?] {
        var out: [String: String?] = saved.mapValues { $0 }
        for k in now.keys where saved[k] == nil { out.updateValue(nil, forKey: k) }
        return out
    }

    func delete(_ entry: Entry) {
        items.removeAll { $0 == entry }
        Task {
            await files.run {
                if SharedFolder.withRoot({ _ in try? FileManager.default.removeItem(at: entry.url) }) == nil {
                    try? FileManager.default.removeItem(at: entry.url)
                }
            }
            await load()
            sendToDrive()
        }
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

/// The copies the sync makes by itself.
enum AutoBackup {
    /// Switches of the versions before 2.51, still passed on to them.
    static let enabledKey = "autoBackup"
    static let periodKey = "autoBackupDays"
    static let lastKey = "autoBackupLast"
    static let keepKey = "autoBackupKeep"
    static let fingerprintKey = "autoBackupFingerprint"
    /// The last copy went to a shared folder, not to the device.
    static let sharedKey = "autoBackupShared"
    /// How many automatic copies are kept (10 unless set).
    static var keep: Int { UserDefaults.standard.object(forKey: keepKey) as? Int ?? 10 }
    /// The AnimeLib sign-in goes into the copies (on unless turned off).
    static let signInKey = "backupSignIn"
    static var includesSignIn: Bool { UserDefaults.standard.object(forKey: signInKey) as? Bool ?? true }
}
