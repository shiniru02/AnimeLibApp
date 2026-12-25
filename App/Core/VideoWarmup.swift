import AVFoundation
import Foundation

/// What a video has loaded, kept up to date as the player reports it. Asking
/// the item itself on a tap waits for the player's own threads: when those
/// were stuck, the whole screen froze.
final class BufferWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [CMTimeRange] = []
    private var observation: NSKeyValueObservation?

    init(_ item: AVPlayerItem) {
        observation = item.observe(\.loadedTimeRanges, options: [.initial, .new]) { [weak self] _, change in
            guard let self, let new = change.newValue else { return }
            self.lock.lock()
            self.ranges = new.map(\.timeRangeValue)
            self.lock.unlock()
        }
    }

    /// Seconds of video loaded from this spot on.
    func buffered(from now: Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return VideoWarmup.buffered(ranges, from: now)
    }
}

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
    /// The next episode, read up to where it starts by a silent player of
    /// its own, paused: the switch to it then plays what is already here.
    private var prerolled: (url: URL, player: AVPlayer, buffer: BufferWatch, start: Double?, at: Date)?
    private var prerolling: AVPlayer?
    private var prerollingURL: URL?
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

    /// Opens a video ahead by its address alone.
    func open(_ url: URL) {
        guard assets[url] == nil else { return }
        let asset = Self.makeAsset(url)
        assets[url] = (asset, Date())
        Task { if (try? await asset.load(.isPlayable)) != true { assets[url] = nil } }
    }

    /// The file opened ahead for this address, if any. Each one is used once.
    func take(_ url: URL) -> AVURLAsset? {
        guard let a = assets.removeValue(forKey: url) else { return nil }
        return Date().timeIntervalSince(a.at) < 120 ? a.asset : nil
    }

    /// The episode read ahead for this address, with the spot it waits at
    /// and what it has loaded.
    /// Its player is handed over: an item can't move to another player.
    func takePlayer(_ url: URL) -> (player: AVPlayer, buffer: BufferWatch, start: Double?)? {
        guard let p = prerolled, p.url == url, let item = p.player.currentItem else { return nil }
        prerolled = nil
        assets[url] = nil
        guard Date().timeIntervalSince(p.at) < 900, item.status == .readyToPlay else {
            p.player.replaceCurrentItem(with: nil)
            return nil
        }
        p.player.isMuted = false
        return (p.player, p.buffer, p.start)
    }

    /// Which of these addresses was opened ahead: it plays without asking
    /// the servers. Any other episode still being read ahead is dropped.
    func ready(_ urls: [URL]) -> URL? {
        if let p = prerolling, let url = prerollingURL, !urls.contains(url) {
            p.replaceCurrentItem(with: nil)
            prerolling = nil
        }
        if let p = prerolled, urls.contains(p.url), Date().timeIntervalSince(p.at) < 900 { return p.url }
        return urls.first { assets[$0].map { Date().timeIntervalSince($0.at) < 120 } ?? false }
    }

    /// Seconds of video loaded from where the item stands.
    static func buffered(_ item: AVPlayerItem) -> Double {
        buffered(item.loadedTimeRanges.map(\.timeRangeValue), from: item.currentTime().seconds)
    }

    nonisolated static func buffered(_ ranges: [CMTimeRange], from now: Double) -> Double {
        // A seek with tolerance can stand a little before the loaded range.
        for r in ranges
        where r.end.seconds > now && r.start.seconds <= now + 3 {
            return r.end.seconds - max(now, r.start.seconds)
        }
        return 0
    }

    /// Opens the video that «Продолжить» would play for this episode; with
    /// `preroll`, also reads it up to the spot it starts from.
    func warm(slug: String, episode: Episode, preroll: Bool = false, anime: Anime? = nil) {
        guard !warming.contains(episode.id) else { return }
        warming.insert(episode.id)
        Task {
            defer { warming.remove(episode.id) }
            let started = Date()
            guard let r = try? await SitePriority.background({ try await API.shared.episode(episode.id) }) else { return }
            let list = TranslationPicker.sorted(r.translations, slug: slug)
            guard let t = TranslationPicker.choose(list, slug: slug), t.isNative,
                  let q = t.pick(Prefs.streamQuality) else { return }
            // Already on the phone: it opens at once without this.
            if SmartCache.shared.file(episode: episode.id, translation: t.id, quality: q.quality) != nil { return }
            let urls = await fastestFirst(await API.shared.videoURLs(t, q))
            // Another episode is being opened: it goes first.
            await SmartCache.shared.playerFirst()
            guard let url = urls.first, assets[url] == nil else { return }
            let asset = Self.makeAsset(url)
            assets[url] = (asset, Date())
            do {
                _ = try await asset.load(.duration)
                log("Заранее открыл видео серии \(episode.number) (\(t.team), \(q.quality)p) за \(Self.ms(since: started)) мс")
            } catch {
                assets[url] = nil
                log("Заранее открыть видео не вышло: \(error.localizedDescription)")
                return
            }
            guard preroll else { return }
            let resume = SiteSync.shared.resume(slug: slug, episode: episode)?.position
            let kodiks = r.translations.filter(\.isKodik)
            let fresh = resume == nil
                ? await PlayerModel.freshStart(anime: anime ?? Anime(slug: slug, title: "", cover: nil), episode: episode, translation: t, kodiks: kodiks)
                : nil
            await self.preroll(url: url, asset: asset, start: resume ?? fresh?.spot, episode: episode)
        }
    }

    private func preroll(url: URL, asset: AVURLAsset, start: Double?, episode: Episode) async {
        let item = AVPlayerItem(asset: asset)
        item.allowedAudioSpatializationFormats = []
        item.preferredForwardBufferDuration = 6
        let buffer = BufferWatch(item)
        prerolled?.player.replaceCurrentItem(with: nil)
        prerolled = nil
        prerolling?.replaceCurrentItem(with: nil)
        let p = AVPlayer.playsOn()
        p.isMuted = true
        p.automaticallyWaitsToMinimizeStalling = false
        prerolling = p
        prerollingURL = url
        p.replaceCurrentItem(with: item)
        for _ in 0..<100 where item.status == .unknown {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard prerolling === p, item.status == .readyToPlay else {
            p.replaceCurrentItem(with: nil)
            return
        }
        if let start, start > 1 {
            let tol = CMTime(seconds: 3, preferredTimescale: 600)
            _ = await p.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
        }
        guard prerolling === p else { return }
        // A paused player reads nothing ahead until asked to get ready.
        if p.status == .readyToPlay { _ = await p.preroll(atRate: 1) }
        guard prerolling === p else { return }
        prerolling = nil
        prerolled = (url, p, buffer, start, Date())
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard prerolled?.player === p else { return }
        log("Серия \(episode.number) ждёт в буфере\(start.map { " с \(Timecode.display($0))" } ?? ""): \(String(format: "%.1f", Self.buffered(item))) с видео")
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

    /// The server an episode was just played from: the first asked next time
    /// where there is no time to ask them all (frames, downloads).
    func noteWinner(_ probe: Probe) {
        guard let host = probe.url.host, host != bestHost else { return }
        bestHost = host
        order.removeAll()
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
        // Use the known fastest host at once (0 ms wait), and recheck in the background.
        if let best = bestHost, let url = urls.first(where: { $0.host == best }) {
            recheck(force: false)
            return [url] + urls.filter { $0 != url }
        }
        if let c = order[key], Date().timeIntervalSince(c.at) < 300 { return c.urls }
        // At most 0.8 s on asking when no best host is known yet.
        let raced: Probe?? = await withTimeout(0.8) { await Self.race(urls, headers: headers) }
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
            guard isVideo(head) else { return nil }
            return Probe(url: url, ms: ms, layout: layout(head))
        } catch {
            return nil
        }
    }

    /// An mp4 begins with one of these boxes; a server's error page doesn't.
    nonisolated static func isVideo(_ d: [UInt8]) -> Bool {
        d.count >= 8 && ["ftyp", "moov", "mdat", "free", "skip", "wide", "styp"].contains(String(bytes: d[4..<8], encoding: .ascii) ?? "")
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

    /// Whether the player already holds the file at this spot.
    static func bufferedAhead(_ item: AVPlayerItem, at t: Double) -> Bool {
        item.loadedTimeRanges.map(\.timeRangeValue).contains { r in
            r.start.seconds <= t && t < r.end.seconds
        }
    }

    /// Reads about 3 MB of the file around a spot (by its share of the
    /// length: the bitrate is near even), so the server has that part
    /// ready when the player jumps there. The bytes themselves are dropped.
    nonisolated static func warmSpot(_ url: URL, fraction: Double, label: String, headers: [String: String]) async {
        // After the start, not competing with it.
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        var head = URLRequest(url: url, timeoutInterval: 10)
        head.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (k, v) in headers { head.setValue(v, forHTTPHeaderField: k) }
        guard let (_, resp) = try? await URLSession.shared.data(for: head),
              let range = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int64($0) }), total > 4_000_000 else { return }
        let mid = Int64(Double(total) * min(max(fraction, 0), 1))
        let from = max(0, mid - 1_000_000)
        let to = min(total - 1, mid + 2_000_000)
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("bytes=\(from)-\(to)", forHTTPHeaderField: "Range")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let start = Date()
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let kb = data.count / 1024
        await MainActor.run { log("Заранее подгрузил место: \(label), \(kb) КБ за \(ms) мс") }
    }
}

/// All the servers of an episode asked at once for the file's first bytes.
/// The first right answer plays; the others' answers are kept, so an error
/// later moves on to a server known to have the file.
@MainActor
final class ServerRace {
    private(set) var good: [VideoWarmup.Probe] = []
    private var bad: Set<URL> = []
    private let urls: [URL]
    private var tasks: [Task<Void, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(_ urls: [URL]) {
        self.urls = urls
        let headers = VideoWarmup.headers
        tasks = urls.map { url in
            Task { [weak self] in
                let probe = await VideoWarmup.probe(url, headers: headers)
                self?.answered(url, probe)
            }
        }
    }

    deinit { tasks.forEach { $0.cancel() } }

    private func answered(_ url: URL, _ probe: VideoWarmup.Probe?) {
        if let probe { good.append(probe) } else { bad.insert(url) }
        guard !good.isEmpty || bad.count == urls.count else { return }
        release()
    }

    /// nil: every server refused or kept silent (for `seconds`, if given).
    func first(within seconds: Double? = nil) async -> VideoWarmup.Probe? {
        guard good.isEmpty, bad.count < urls.count else { return good.first }
        let limit = seconds.map { s in
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
                if !Task.isCancelled { self?.release() }
            }
        }
        await withCheckedContinuation { waiters.append($0) }
        limit?.cancel()
        return good.first
    }

    private func release() {
        waiters.forEach { $0.resume() }
        waiters = []
    }

    /// The ones that have the file, then those still silent, then the rest.
    func order(_ list: [URL]) -> [URL] {
        let has = good.map(\.url).filter(list.contains)
        return has + list.filter { !has.contains($0) && !bad.contains($0) } + list.filter(bad.contains)
    }

    func refused(_ url: URL) -> Bool { bad.contains(url) }
}

extension AVPlayer {
    /// A player whose video goes on when the app leaves the screen (the
    /// notification shade pulled, the phone locked): iOS would pause it.
    static func playsOn() -> AVPlayer {
        let p = AVPlayer()
        p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        #if DEBUG
        // UI tests: silent from the first frame, not muted later.
        if ProcessInfo.processInfo.arguments.contains("-UITestFixtures") { p.isMuted = true }
        #endif
        return p
    }
}
