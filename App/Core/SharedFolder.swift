import Foundation

/// The folder the user picked once (iCloud Drive or any other): the app makes
/// its own «AnimeLib» inside and keeps backups and the watching spots there.
/// Nothing here may run on the main thread: iCloud can take its time.
enum SharedFolder {
    static let bookmarkKey = "backupFolderBookmark"
    static let name = "AnimeLib"

    /// iCloud Drive itself, for the folder picker to open at.
    static let iCloudDrive = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs",
                                 isDirectory: true)

    static var isChosen: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    /// Remembers the picked folder and makes «AnimeLib» in it.
    static func choose(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: appFolder(in: url), withIntermediateDirectories: true)
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
    }

    static func forget() { UserDefaults.standard.removeObject(forKey: bookmarkKey) }

    static func resolve() -> URL? {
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
        let parts = appFolder(in: root).pathComponents
        if let i = parts.firstIndex(of: "com~apple~CloudDocs") {
            return (["iCloud Drive"] + parts[(i + 1)...]).joined(separator: " / ")
        }
        if let i = parts.firstIndex(of: "File Provider Storage") {
            return (["На устройстве"] + parts[(i + 1)...]).joined(separator: " / ")
        }
        return parts.suffix(2).joined(separator: " / ")
    }

    /// Runs with the picked folder open; nil when none is picked or it is gone.
    static func withRoot<T>(_ body: (URL) throws -> T) rethrows -> T? {
        guard let root = resolve() else { return nil }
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
