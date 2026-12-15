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
    /// The server that answers fastest. It is kept, across launches too,
    /// for as long as it stays the fastest: a check in the background after
    /// each start, or a slow or failed start, moves it to another server.
    private var bestHost: String? = UserDefaults.standard.string(forKey: VideoWarmup.bestKey) {
        didSet { UserDefaults.standard.set(bestHost, forKey: Self.bestKey) }
    }
    private static let bestKey = "bestVideoHost"
    private var lastCheck = Date.distantPast
    private var checking = false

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

    /// A server that failed or didn't answer in time stops being the best
    /// one; the next episode asks every server again.
    func forget(_ host: String?) {
        guard let host, bestHost == host else { return }
        log("Сервер видео \(host) больше не считаю лучшим")
        bestHost = nil
        order.removeAll()
    }

    /// How long the best server took to give a playable video. A slow start
    /// asks every server again in the background.
    func noteStart(_ url: URL, seconds: Double) {
        guard url.host == bestHost, seconds > 4 else { return }
        log("Лучший сервер \(url.host ?? "?") отдал видео за \(String(format: "%.1f", seconds)) с, проверяю остальные")
        recheck(force: true)
    }

    private var lastURLs: [URL] = []

    /// The address on the fastest server known, without checking again
    /// (for episode frames, which don't need a fresh check each time).
    func preferred(_ urls: [URL]) -> URL? {
        if let best = bestHost, let url = urls.first(where: { $0.host == best }) { return url }
        return urls.first
    }

    /// The same addresses, the fastest server put first.
    func fastestFirst(_ urls: [URL]) async -> [URL] {
        guard urls.count > 1 else { return urls }
        lastURLs = urls
        let key = urls.map(\.absoluteString).joined(separator: " ")
        let headers = Self.headers
        // The remembered best server, unless another one clearly answers
        // first in a short race (at most 0.6 s): a server can slow down
        // between starts.
        if let best = bestHost, let url = urls.first(where: { $0.host == best }) {
            let raced: Probe?? = await withTimeout(0.6) { await Self.race(urls, headers: headers) }
            if let w = raced ?? nil, w.url.host != best {
                log("Сервер \(w.url.host ?? "?") ответил первым (\(w.ms) мс), открываю на нём, а не на \(best)")
                recheck(force: true)
                return [w.url] + urls.filter { $0 != w.url }
            }
            log("Сервер видео \(best) пока самый быстрый, открываю\(raced == nil ? " (гонка не успела)" : "")")
            recheck(force: false)
            return [url] + urls.filter { $0 != url }
        }
        if let c = order[key], Date().timeIntervalSince(c.at) < 300 { return c.urls }
        // At most a second and a half on asking: then the list as it is.
        let raced: Probe?? = await withTimeout(1.5) { await Self.race(urls, headers: headers) }
        guard let winner = raced ?? nil else {
            log("Ни один сервер видео не ответил на проверку быстро, беру по порядку")
            return urls
        }
        if let host = winner.url.host { bestHost = host }
        lastCheck = Date()
        log("Быстрее всех ответил сервер \(winner.url.host ?? "?"): \(winner.ms) мс\(winner.layout)")
        let result = [winner.url] + urls.filter { $0 != winner.url }
        order[key] = (result, Date())
        return result
    }

    /// Asks every server in the background, at most every 10 minutes unless
    /// a start was slow. Another server becomes the best one only when it is
    /// clearly faster, so a single lucky answer doesn't move it.
    private func recheck(force: Bool) {
        let urls = lastURLs
        guard urls.count > 1, !checking, force || Date().timeIntervalSince(lastCheck) > 600 else { return }
        checking = true
        lastCheck = Date()
        let headers = Self.headers
        Task {
            defer { checking = false }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let probes = await Self.probeAll(urls, headers: headers)
            guard let fastest = probes.min(by: { $0.ms < $1.ms }), let host = fastest.url.host else { return }
            let current = probes.first { $0.url.host == bestHost }
            let times = probes.map { "\($0.url.host ?? "?") \($0.ms) мс" }.joined(separator: ", ")
            guard host != bestHost else {
                log("Проверка серверов: лучший по-прежнему \(host) (\(times))")
                return
            }
            let clearlyFaster: Bool
            if let current {
                let limit: Double = Double(current.ms) * 0.7
                clearlyFaster = Double(fastest.ms) < limit && current.ms - fastest.ms > 150
            } else {
                clearlyFaster = true
            }
            if clearlyFaster {
                log("Проверка серверов: теперь быстрее \(host) (\(times))")
                bestHost = host
                order.removeAll()
            } else {
                log("Проверка серверов: \(bestHost ?? "?") остаётся (\(times))")
            }
        }
    }

    /// Every server's time to the first bytes; ones that didn't answer are left out.
    nonisolated static func probeAll(_ urls: [URL], headers: [String: String]) async -> [Probe] {
        await withTaskGroup(of: Probe?.self) { group in
            for u in urls { group.addTask { await Self.probe(u, headers: headers) } }
            var out: [Probe] = []
            for await r in group { if let r { out.append(r) } }
            return out
        }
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
