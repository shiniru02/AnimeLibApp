import AVFoundation
import Foundation

/// Gets the video behind «Продолжить» ready while the title page is still on
/// screen, and finds which video server answers fastest.
///
/// Most of the wait before an episode starts is the video file itself: the
/// player first reads the file's index (where each second lies), then jumps
/// to the spot to continue from. Opening the file early does the first part
/// before the tap.
@MainActor
final class VideoWarmup {
    static let shared = VideoWarmup()

    private var assets: [URL: (asset: AVURLAsset, at: Date)] = [:]
    private var order: [String: (urls: [URL], at: Date)] = [:]
    private var warming: Set<Int> = []
    /// The server that answered first last time; the next episodes go to it
    /// straight away instead of asking every server again.
    private var bestHost: (host: String, at: Date)?

    static var headers: [String: String] {
        ["Referer": Prefs.site + "/", "User-Agent": Config.userAgent]
    }

    static func makeAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }

    /// The file opened ahead for this address, if any. Each one is used once.
    func take(_ url: URL) -> AVURLAsset? {
        guard let a = assets.removeValue(forKey: url) else { return nil }
        return Date().timeIntervalSince(a.at) < 600 ? a.asset : nil
    }

    /// Opens the video that «Продолжить» would play for this episode.
    func warm(slug: String, episode: Episode) {
        guard !warming.contains(episode.id) else { return }
        warming.insert(episode.id)
        Task {
            defer { warming.remove(episode.id) }
            let started = Date()
            guard let r = try? await API.shared.episode(episode.id) else { return }
            let list = TranslationPicker.sorted(r.translations)
            guard let t = TranslationPicker.choose(list, slug: slug), t.isNative,
                  let q = t.pick(Prefs.quality) else { return }
            let urls = await fastestFirst(await API.shared.videoURLs(t, q))
            guard let url = urls.first, assets[url] == nil else { return }
            let asset = Self.makeAsset(url)
            assets[url] = (asset, Date())
            do {
                _ = try await asset.load(.duration)
                log("Заранее открыл видео серии \(episode.number) (\(t.team), \(q.quality)p) за \(Self.ms(since: started)) мс")
            } catch {
                assets[url] = nil
                log("Заранее открыть видео не вышло: \(error.localizedDescription)")
            }
        }
    }

    /// A server that failed or was slow is asked again next time.
    func forget(_ host: String?) {
        guard let host, bestHost?.host == host else { return }
        bestHost = nil
        order.removeAll()
    }

    /// The same addresses, the server that answered first put first.
    func fastestFirst(_ urls: [URL]) async -> [URL] {
        guard urls.count > 1 else { return urls }
        let key = urls.map(\.absoluteString).joined(separator: " ")
        if let c = order[key], Date().timeIntervalSince(c.at) < 300 { return c.urls }
        if let best = bestHost, Date().timeIntervalSince(best.at) < 1800,
           let url = urls.first(where: { $0.host == best.host }) {
            log("Сервер видео \(best.host) был быстрее всех недавно, открываю сразу")
            return [url] + urls.filter { $0 != url }
        }
        let headers = Self.headers
        // At most a second and a half on asking: then the list as it is.
        let raced: Probe?? = await withTimeout(1.5) { await Self.race(urls, headers: headers) }
        guard let winner = raced ?? nil else {
            log("Ни один сервер видео не ответил на проверку быстро, беру по порядку")
            return urls
        }
        if let host = winner.url.host { bestHost = (host, Date()) }
        log("Быстрее всех ответил сервер \(winner.url.host ?? "?"): \(winner.ms) мс\(winner.layout)")
        let result = [winner.url] + urls.filter { $0 != winner.url }
        order[key] = (result, Date())
        return result
    }

    nonisolated static func race(_ urls: [URL], headers: [String: String]) async -> Probe? {
        await withTaskGroup(of: Probe?.self) { group in
            for u in urls { group.addTask { await Self.probe(u, headers: headers) } }
            for await r in group {
                if let r {
                    group.cancelAll()
                    return r
                }
            }
            return nil
        }
    }

    struct Probe: Sendable {
        let url: URL
        let ms: Int
        let layout: String
    }

    /// Asks the server for the first bytes of the file only.
    nonisolated static func probe(_ url: URL, headers: [String: String]) async -> Probe? {
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("bytes=0-63", forHTTPHeaderField: "Range")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let start = Date()
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            defer { bytes.task.cancel() }
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            var head: [UInt8] = []
            for try await b in bytes {
                head.append(b)
                if head.count >= 64 { break }
            }
            return Probe(url: url, ms: ms, layout: layout(head))
        } catch {
            return nil
        }
    }

    /// Whether the file's index comes before the video or after it. After
    /// it means the player has to fetch the end of the file first.
    nonisolated static func layout(_ d: [UInt8]) -> String {
        guard d.count >= 16, String(bytes: d[4..<8], encoding: .ascii) == "ftyp" else { return "" }
        let size = Int(d[0]) << 24 | Int(d[1]) << 16 | Int(d[2]) << 8 | Int(d[3])
        guard size >= 8, size + 8 <= d.count else { return "" }
        switch String(bytes: d[(size + 4)..<(size + 8)], encoding: .ascii) ?? "" {
        case "moov": return ", оглавление файла в начале"
        case "mdat": return ", оглавление файла в конце (плееру нужен лишний запрос)"
        default: return ""
        }
    }

    static func ms(since d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }
}
