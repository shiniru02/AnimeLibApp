import Foundation

/// Where backups and the watching spots are kept for all the user's devices:
/// the app's own folder in iCloud, the app's hidden one on Google Drive, or
/// another one picked in the settings. «AnimeLib» is made inside.
/// Nothing here may run on the main thread: iCloud can take its time.
enum SharedFolder {
    static let bookmarkKey = "backupFolderBookmark"
    static let name = "AnimeLib"

    /// iCloud Drive itself, for the folder picker to open at.
    static let iCloudDrive = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs",
                                 isDirectory: true)

    /// What the user chose in the settings.
    enum Place: String { case cloud, drive, folder }
    static let placeKey = "syncPlace"

    static var place: Place {
        _ = settled
        let d = UserDefaults.standard
        return place(kept: d.string(forKey: placeKey), hasFolder: d.data(forKey: bookmarkKey) != nil, usesCloud: false)
    }

    /// Google Drive unless something else was chosen. Before 2.50 it was
    /// iCloud, and a device whose copies already go there stays with it.
    static func place(kept: String?, hasFolder: Bool, usesCloud: Bool) -> Place {
        let chosen = kept.flatMap(Place.init)
        if let chosen, chosen != .folder || hasFolder { return chosen }
        if hasFolder { return .folder }
        return usesCloud ? .cloud : .drive
    }

    /// Decided once, the first time it is asked for.
    private static let settled: Void = {
        let d = UserDefaults.standard
        guard d.string(forKey: placeKey) == nil else { return }
        use(place(kept: nil, hasFolder: d.data(forKey: bookmarkKey) != nil, usesCloud: d.bool(forKey: AutoBackup.sharedKey)))
    }()

    static func use(_ place: Place) { UserDefaults.standard.set(place.rawValue, forKey: placeKey) }

    /// The one switch in Settings → Синхронизация, this device's own. Off:
    /// nothing is sent or taken in, no copies are made by themselves.
    static let enabledKey = "syncEnabled"
    static var syncs: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static var isPicked: Bool { place == .folder }
    static var isDrive: Bool { place == .drive }
    /// A folder common to the devices is in use: the picked one or iCloud's.
    static var isShared: Bool { isPicked || isDrive || cloud.folder != nil }
    /// False only when it is known that there is none.
    static var mayBeShared: Bool { isPicked || isDrive || !cloud.isMissing }

    static let cloud = CloudFolder()

    /// Remembers the picked folder and makes «AnimeLib» in it.
    static func choose(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: appFolder(in: url), withIntermediateDirectories: true)
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        use(.folder)
    }

    static var hasPicked: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    /// Back to the app's own folder.
    static func forget() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        use(.cloud)
    }

    private static func resolve() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: bookmarkKey)
            }
        }
        return url
    }

    /// «AnimeLib» inside the picked folder; the folder itself when it is
    /// already that one (picked on the second device).
    static func appFolder(in root: URL) -> URL {
        root.lastPathComponent.lowercased() == name.lowercased()
            ? root : root.appendingPathComponent(name, isDirectory: true)
    }

    /// «iCloud Drive / AnimeLib» for the settings.
    static func title(of root: URL) -> String {
        if root == DriveSync.mirror { return "Google Drive" }
        let parts = appFolder(in: root).pathComponents
        // The app's own folder: «Mobile Documents/<container>/Documents/AnimeLib».
        if let i = parts.firstIndex(of: "Mobile Documents"), parts.count > i + 2, parts[i + 2] == "Documents" {
            return (["iCloud Drive"] + parts[(i + 3)...]).joined(separator: " / ")
        }
        if let i = parts.firstIndex(of: "com~apple~CloudDocs") {
            return (["iCloud Drive"] + parts[(i + 1)...]).joined(separator: " / ")
        }
        if let i = parts.firstIndex(of: "File Provider Storage") {
            return (["На устройстве"] + parts[(i + 1)...]).joined(separator: " / ")
        }
        return parts.suffix(2).joined(separator: " / ")
    }

    /// Runs with the shared folder open; nil when there is none or the picked
    /// one is gone.
    static func withRoot<T>(_ body: (URL) throws -> T) rethrows -> T? {
        let found: URL? = switch place {
        case .folder: resolve()
        case .drive: DriveSync.mirror
        case .cloud: cloud.find()
        }
        guard let root = found else { return nil }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        return try body(root)
    }

    /// The .json files in a folder, also the ones iCloud has not brought to
    /// this device yet (it shows those as «.name.json.icloud»).
    static func jsonFiles(in dir: URL) -> [(url: URL, date: Date, size: Int64)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return [] }
        return urls.compactMap { url in
            guard let real = realName(url.lastPathComponent), real.lowercased().hasSuffix(".json"),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { return nil }
            return (dir.appendingPathComponent(real), v.contentModificationDate ?? .distantPast, Int64(v.fileSize ?? 0))
        }
    }

    /// «.a.json.icloud» → «a.json»; other hidden files are left out.
    static func realName(_ file: String) -> String? {
        guard file.hasPrefix(".") else { return file }
        guard file.hasSuffix(".icloud") else { return nil }
        return String(file.dropFirst().dropLast(".icloud".count))
    }

    /// Reads through the system's file coordination: a file that is still in
    /// iCloud is downloaded first. `coordinator` can be cancelled from outside.
    static func read(_ url: URL, with coordinator: NSFileCoordinator = NSFileCoordinator()) throws -> Data {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var failed: NSError?
        var result: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &failed) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let failed { throw failed }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var failed: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failed) { u in
            result = Result { try data.write(to: u, options: .atomic) }
        }
        if let failed { throw failed }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        try result.get()
    }
}

/// The app's own folder in iCloud. The system finds (and makes) it when
/// asked, which can take time; the answer is kept.
final class CloudFolder: @unchecked Sendable {
    private enum Answer { case unknown, missing, found(URL) }
    private let lock = NSLock()
    private var answer = Answer.unknown
    private var logged: Bool?
    private let ask: @Sendable () -> URL?

    init(ask: @escaping @Sendable () -> URL? = CloudFolder.system) { self.ask = ask }

    private static let system: @Sendable () -> URL? = {
        #if DEBUG
        // Two simulators can be given one folder of the Mac instead of iCloud.
        if let path = UserDefaults.standard.string(forKey: "UITestCloudFolder") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.url(forUbiquityContainerIdentifier: nil)?
            .appendingPathComponent("Documents", isDirectory: true)
    }

    var folder: URL? {
        lock.withLock { if case .found(let url) = answer { return url } else { return nil } }
    }

    var isMissing: Bool {
        lock.withLock { if case .missing = answer { return true } else { return false } }
    }

    /// Not on the main thread.
    func find() -> URL? {
        if let folder { return folder }
        if isMissing { return nil }
        let url = ask()
        let news = lock.withLock {
            answer = url.map(Answer.found) ?? .missing
            defer { logged = url != nil }
            return logged != (url != nil)
        }
        if news { log(url == nil ? "Папка в iCloud недоступна, копии остаются на устройстве" : "Папка в iCloud готова") }
        return url
    }

    /// iCloud may have been turned on or off since: the next `find` asks again.
    func recheck() { lock.withLock { answer = .unknown } }
}

extension DispatchQueue {
    /// Work that can wait on files, off the main thread and off Swift's own threads.
    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            self.async { c.resume(with: Result { try work() }) }
        }
    }

    func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in
            self.async { c.resume(returning: work()) }
        }
    }
}
