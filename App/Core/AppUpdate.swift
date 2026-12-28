import CryptoKit
import Foundation
import Observation

/// Settings → О программе: the newest release from GitHub, downloaded and
/// handed to the share sheet without a visit to the site.
@MainActor
@Observable
final class AppUpdate {
    static let shared = AppUpdate()

    struct Release: Equatable, Sendable {
        let version: String
        let url: URL
        let size: Int
        let sha256: String?
        /// A test build: a pre-release on GitHub.
        let beta: Bool

        /// GitHub's answer about a release; nil without the app's file in it.
        init?(_ j: JSON) {
            guard j["draft"].bool != true, let tag = j["tag_name"].string,
                  let file = j["assets"].array.first(where: { $0["name"].string == AppUpdate.fileName }),
                  let url = file["browser_download_url"].string.flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
            version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            self.url = url
            size = file["size"].int ?? 0
            sha256 = file["digest"].string.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            beta = j["prerelease"].bool == true
        }

        #if DEBUG
        init(testing version: String) {
            self.version = version
            url = URL(fileURLWithPath: "/")
            size = 3_600_000
            sha256 = nil
            beta = false
        }
        #endif
    }

    nonisolated static let fileName = "AnimeLib.ipa"
    private static let latest = URL(string: "https://api.github.com/repos/shiniru02/AnimeLibApp/releases/latest")!
    /// The last releases, test builds among them.
    private static let all = URL(string: "https://api.github.com/repos/shiniru02/AnimeLibApp/releases?per_page=20")!

    /// Settings → «Получать бета-обновления».
    static var wantsBeta: Bool { UserDefaults.standard.bool(forKey: Prefs.Key.betaUpdates) }

    /// The newest version in GitHub's list: test builds only when asked for.
    nonisolated static func newest(_ list: [JSON], beta: Bool) -> Release? {
        list.compactMap(Release.init)
            .filter { beta || !$0.beta }
            .max { isNewer($1.version, than: $0.version) }
    }

    private(set) var release: Release?
    /// 0 to 1 while the file is coming.
    private(set) var progress: Double?
    @ObservationIgnored private var checkedAt: Date?
    /// The version whose card was closed: only a later one is offered again.
    private var closed = UserDefaults.standard.string(forKey: closedKey)
    private static let closedKey = "updateClosed"

    private static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var title: String {
        if let progress { return "Скачивается… \(Int(progress * 100)) %" }
        guard let release else { return "Скачать последнюю версию" }
        return Self.isNewer(release.version, than: Self.current) ? "Скачать обновление \(release.version)"
            : "Скачать AnimeLib \(release.version)"
    }

    /// «О программе» offers the file only when it is newer than this one.
    var offersDownload: Bool {
        progress != nil || release.map { Self.isNewer($0.version, than: Self.current) } == true
    }

    /// The version for the card over the tabs: newer than this one, not closed.
    var offered: Release? {
        guard let release, Self.isNewer(release.version, than: Self.current), release.version != closed else { return nil }
        return release
    }

    func close() {
        closed = release?.version
        UserDefaults.standard.set(closed, forKey: Self.closedKey)
    }

    /// «2.58.1» is newer than «2.58», «2.60» than «2.9».
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    /// Beta updates turned on or off: asked again at once.
    func recheck() async {
        checkedAt = nil
        // Turned off: a test build isn't offered even if GitHub is silent.
        if !Self.wantsBeta, release?.beta == true { release = nil }
        await check()
    }

    /// Asked as the app or the settings open, at most once in ten minutes.
    func check() async {
        if release != nil, let checkedAt, Date().timeIntervalSince(checkedAt) < 600 { return }
        do { try await ask() } catch { log("Обновление: GitHub не ответил — \(errorText(error))") }
    }

    private func ask() async throws {
        #if DEBUG
        if API.fixtures {
            release = Release(testing: UserDefaults.standard.string(forKey: "UITestUpdate") ?? "2.0")
            if let held = UserDefaults.standard.string(forKey: "UITestUpdateProgress") { progress = Double(held) }
            return
        }
        #endif
        let beta = Self.wantsBeta
        var req = URLRequest(url: beta ? Self.all : Self.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let answer = status == 200 ? try JSON.parse(data) : nil
        guard let answer, let found = beta ? Self.newest(answer.array, beta: true) : Release(answer) else {
            throw APIError(status: status == 200 ? 0 : status, message: "Релиз не найден")
        }
        release = found
        checkedAt = Date()
        log("Обновление: на GitHub \(found.version)\(found.beta ? " (бета)" : ""), стоит \(Self.current)")
    }

    /// The newest file, in the app's own folder: it is seen in Files as
    /// «AnimeLib», whatever comes of the share sheet.
    func download() async throws -> URL {
        progress = 0
        defer { progress = nil }
        try await ask()
        guard let release else { throw APIError(status: 0, message: "Релиз не найден") }
        let place = URL.documentsDirectory.appendingPathComponent(Self.fileName)
        #if DEBUG
        if API.fixtures {
            try Data("test".utf8).write(to: place)
            return place
        }
        #endif
        let watcher = Watcher { done in Task { @MainActor in if self.progress != nil { self.progress = done } } }
        let (temp, response) = try await URLSession.shared.download(for: URLRequest(url: release.url, timeoutInterval: 60),
                                                                    delegate: watcher)
        defer { try? FileManager.default.removeItem(at: temp) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw APIError(status: status, message: "Файл не скачался") }
        let data = try Data(contentsOf: temp)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard release.size == 0 || data.count == release.size, release.sha256 == nil || release.sha256 == sum else {
            throw APIError(status: 0, message: "Файл скачался с ошибкой, попробуйте ещё раз")
        }
        try data.write(to: place, options: .atomic)
        log("Обновление: \(release.version) скачано, \(ByteText.string(Int64(data.count)))")
        return place
    }

    /// How far the file has come.
    private final class Watcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let tell: @Sendable (Double) -> Void
        private var watching: NSKeyValueObservation?
        init(_ tell: @escaping @Sendable (Double) -> Void) { self.tell = tell }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watching = task.progress.observe(\.fractionCompleted) { [tell] p, _ in tell(p.fractionCompleted) }
        }
    }
}
