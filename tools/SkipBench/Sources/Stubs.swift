import Foundation

// Stand-ins for the parts of the app the skip search touches, so the app's
// own SkipDetector / Mp4Audio / OpenSkips / KodikStream run on a Mac as they are.

enum BenchLog {
    nonisolated(unsafe) static var lines: [String] = []
    static let lock = NSLock()
    nonisolated(unsafe) static var quiet = false
    static func add(_ s: String) {
        lock.lock(); lines.append(s); lock.unlock()
        if !quiet { FileHandle.standardError.write(("  · " + s + "\n").data(using: .utf8)!) }
    }
    static func mark() -> Int { lock.lock(); defer { lock.unlock() }; return lines.count }
    static func since(_ i: Int) -> [String] { lock.lock(); defer { lock.unlock() }; return Array(lines[i...]) }
}

func log(_ message: String) { BenchLog.add(message) }

enum Config {
    static let siteId = 5
    static let apiHosts = ["https://api.cdnlibs.org"]
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let fallbackVideoServers: [VideoServer] = [
        VideoServer(id: "main", url: "https://video1.cdnlibs.org/.%D0%B0s/"),
        VideoServer(id: "secondary_1", url: "https://video2.cdnlibs.org/"),
    ]
}

enum Prefs {
    static let site = "https://animelib.org"
    static let apiHost = "https://api.cdnlibs.org"
    static let detectSkipsCellular = true
}

enum Timecode {
    static func display(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

enum SitePriority {
    static func background<T>(_ work: () async throws -> T) async rethrows -> T { try await work() }
}

struct APIError: LocalizedError {
    let status: Int
    var errorDescription: String? { "HTTP \(status)" }
}

/// The site's API without an account: GET only, waits out 429.
final class API: @unchecked Sendable {
    static let shared = API()
    private let lock = NSLock()
    private var cache: [Int: (animeId: Int?, translations: [Translation])] = [:]

    func call(_ path: String, query: [(String, String)] = []) async throws -> JSON {
        var c = URLComponents(string: Prefs.apiHost + "/api" + path)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var req = URLRequest(url: c.url!, timeoutInterval: 20)
        for (k, v) in ["Accept": "application/json", "Site-Id": "5", "Origin": Prefs.site,
                       "Referer": Prefs.site + "/", "User-Agent": Config.userAgent] { req.setValue(v, forHTTPHeaderField: k) }
        for attempt in 0..<6 {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 { try await Task.sleep(nanoseconds: UInt64(10 + attempt * 10) * 1_000_000_000); continue }
            guard status < 400 else { throw APIError(status: status) }
            return try JSON.parse(data)
        }
        throw APIError(status: 429)
    }

    func episodes(_ slug: String) async throws -> [Episode] {
        let json = try await call("/episodes", query: [("anime_id", slug)])
        return json.data.array.enumerated().compactMap { Episode($0.element, index: $0.offset) }.sorted { $0.itemNumber < $1.itemNumber }
    }

    func episode(_ id: Int) async throws -> (animeId: Int?, translations: [Translation]) {
        lock.lock(); let hit = cache[id]; lock.unlock()
        if let hit { return hit }
        let json = try await call("/episodes/\(id)").data
        let r = (animeId: json["anime_id"].int, translations: json["players"].array.compactMap(Translation.init))
        lock.lock(); cache[id] = r; lock.unlock()
        return r
    }

    func videoURLs(_ t: Translation, _ q: Translation.Quality) async -> [URL] {
        var href = q.href
        if href.hasPrefix("//") { href = "https:" + href }
        if href.hasPrefix("http") { return URL.lib(href).map { [$0] } ?? [] }
        return Config.fallbackVideoServers.compactMap { URL.lib($0.url + href) }
    }
}

struct DownloadItem { let translation: Translation }

@MainActor final class DownloadManager {
    static let shared = DownloadManager()
    func local(_ episodeId: Int) -> DownloadItem? { nil }
    func fileURL(_ item: DownloadItem) -> URL? { nil }

    /// As the app's DownloadManager.source.
    nonisolated static func source(_ t: Translation, quality: Int, fresh: Bool = false) async -> (quality: Int, urls: [URL])? {
        if t.isNative {
            guard let q = t.qualities.first(where: { $0.quality == quality }) ?? t.pick(quality) else { return nil }
            let urls = await API.shared.videoURLs(t, q)
            return urls.isEmpty ? nil : (q.quality, urls)
        }
        guard t.isKodik, let page = t.src.flatMap({ URL.lib($0) }) else { return nil }
        let files = (await PlayerModel.kodikLinks(page, fresh) ?? [:]).compactMapValues(KodikStream.file)
        let have = files.keys.sorted(by: >)
        let limit = quality == 0 ? Int.max : quality
        guard let q = have.first(where: { $0 <= limit }) ?? have.last, let url = files[q] else { return (quality, []) }
        return (q, [url])
    }
}

enum PlayerModel {
    nonisolated(unsafe) static var kodikLinks: (URL, Bool) async -> [Int: URL]? = { await KodikStream.shared.links($0, fresh: $1) }
}

actor VideoWarmup {
    static let shared = VideoWarmup()
    func preferred(_ urls: [URL]) -> URL? { urls.first }
    func fastestFirst(_ urls: [URL]) -> [URL] { urls }
}

final class SyncItems: @unchecked Sendable {
    static let shared = SyncItems()
    enum Kind { case skips, settings }
    func changed(_ kind: Kind) {}
}
