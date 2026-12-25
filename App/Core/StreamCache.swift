import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// What a streamed file is, so a finished one joins the smart cache.
struct StreamMeta: Sendable {
    let episodeId: Int
    let translationId: Int
    let quality: Int
    let slug: String
    let animeTitle: String
    let episodeNumber: String
    let team: String
    let translation: Translation
}

/// The episode on screen goes through here: the player asks this object
/// for bytes instead of the server. Every byte from the server is also
/// written to a file, and a byte already in the file is given from it.
/// While the player has what it needs, the rest of the file is fetched
/// too, so a minute or so after the start the whole episode is on the
/// phone: jumps and skips are instant, a slow server can't freeze it.
///
/// Kodik gives each connection little (0.3 MB/s) and its links go out of
/// date: its file comes in pieces over several connections, first what the
/// player waits for, and a new link is asked for here, unseen by the player.
///
/// One serial queue owns all the state: the player's requests, the
/// server's answers and the file.
final class StreamCache: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    static let scheme = "animelib-stream"

    // MARK: Registry (any thread)

    private static let lock = NSLock()
    private static var registry: [StreamCache] = []

    private static func key(_ u: URL) -> String { (u.host ?? "") + u.path + "?" + (u.query ?? "") }

    /// An asset that plays `url` through the cache. The same address keeps
    /// its file (a reopened video doesn't start over); at most three are
    /// kept, the oldest dropped.
    /// `others`: there are more servers to try, so a refusal is told at once.
    /// `renew`: a new address of the same file, for Kodik.
    static func asset(_ url: URL, meta: StreamMeta, headers: [String: String], others: Bool = false,
                      renew: (@Sendable () async -> URL?)? = nil) -> AVURLAsset {
        // Kodik's address is another one each time, the file is the same.
        let shown = meta.translation.isKodik
            ? URL(string: "\(scheme)://kodik/\(meta.episodeId)-\(meta.translationId)-\(meta.quality).mp4") ?? url : url
        lock.lock()
        let c: StreamCache
        if let found = registry.first(where: { $0.name == key(shown) && !$0.retired }) {
            c = found
            c.queue.async { c.move(to: url) }
        } else {
            c = StreamCache(remote: url, name: key(shown), meta: meta, headers: headers, renew: renew)
            registry.append(c)
            while registry.count > 3 { registry.removeFirst().retire() }
        }
        lock.unlock()
        c.queue.async { c.others = others }
        var comps = URLComponents(url: shown, resolvingAgainstBaseURL: false)
        comps?.scheme = scheme
        let asset = AVURLAsset(url: comps?.url ?? url)
        asset.resourceLoader.setDelegate(c, queue: c.queue)
        return asset
    }

    /// The server is alive but has said nothing about the file yet: the
    /// request is taken as lost and sent anew on a fresh connection.
    static func askAgain(_ url: URL) {
        lock.lock()
        let c = registry.first { $0.name == key(url) && !$0.retired }
        lock.unlock()
        guard let c else { return }
        c.session.flush { [weak c] in
            c?.queue.async {
                guard let c, !c.retired, c.total == nil else { return }
                for j in c.jobs.values { c.cancel(j) }
                c.pump()
            }
        }
    }

    static func isStream(_ asset: AVAsset?) -> Bool { (asset as? AVURLAsset)?.url.scheme == scheme }

    /// Only the episode on screen fills its file to the end; nil stops all.
    static func activate(_ asset: AVAsset?) {
        let u = (asset as? AVURLAsset)?.url
        let k = u?.scheme == scheme ? u.map(key) : nil
        lock.lock()
        let list = registry
        lock.unlock()
        for c in list { c.setActive(k != nil && c.name == k) }
    }

    /// The episode on screen is still being fetched to the phone.
    static var filling: Bool {
        lock.lock()
        defer { lock.unlock() }
        return registry.contains { $0.fillingFlag }
    }

    /// How much of an episode the player has saved.
    struct Saved: Sendable {
        let file: URL
        /// From the file's first byte without a gap, and in all.
        let start: Int64
        let bytes: Int64
        let total: Int64
        let filling: Bool
    }

    static func saved(episode: Int, translation: Int, quality: Int) -> Saved? {
        lock.lock()
        defer { lock.unlock() }
        return registry.compactMap { c in
            c.meta.episodeId == episode && c.meta.translationId == translation && c.meta.quality == quality ? c.savedNow : nil
        }.last
    }

    // MARK: State (on `queue`)

    private var remote: URL
    private let name: String
    let meta: StreamMeta
    /// Set for a file that comes in pieces over several connections.
    private let renew: (@Sendable () async -> URL?)?
    private var inParts: Bool { renew != nil }
    private var sessions: [URLSession] = []
    /// Connections at once: fewer when the server says it is too many.
    private var connections = StreamCache.most
    private var renewing = false
    /// Failures in a row (one a second), and new links in a row that gave nothing.
    private var strikes = 0
    private var renewals = 0
    /// Since when the player waits with nothing at all coming.
    private var silentSince: Date?
    /// Up to where the player was given the file.
    private var front: Int64 = 0
    static let most = 6
    private static let silence = 3.0
    private static let small: Int64 = 256_000
    private static let large: Int64 = 2_000_000
    private let headers: [String: String]
    let queue = DispatchQueue(label: "stream-cache", qos: .userInitiated)
    private var session: URLSession!
    private var file: URL
    private var handle: FileHandle?
    private var total: Int64?
    private var others = false
    /// Byte ranges in the file, sorted and merged.
    private var have: [Range<Int64>] = []
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var jobs: [ObjectIdentifier: Job] = [:]
    private var active = false
    private var complete = false
    private(set) var retired = false
    private var failures: [ObjectIdentifier: Int] = [:]
    private var fillRetryAt = Date.distantPast
    private var pumpQueued = false
    private var startedAt = Date()
    private var loggedFill = false
    /// Read by `filling` (under the registry lock).
    private var fillingFlag = false
    /// Read by `saved` (under the registry lock).
    private var savedNow: Saved?
    private var toldAt = Date.distantPast

    private final class Job {
        let task: URLSessionDataTask
        /// Which of the connections it uses.
        var line = 0
        var next: Int64
        let end: Int64?
        /// The player's request this answers; nil: fetched for the file only.
        weak var owner: AVAssetResourceLoadingRequest?
        var suspended = false
        init(task: URLSessionDataTask, next: Int64, end: Int64?, owner: AVAssetResourceLoadingRequest?) {
            self.task = task
            self.next = next
            self.end = end
            self.owner = owner
        }
        var isFiller: Bool { owner == nil }
    }

    private init(remote: URL, name: String, meta: StreamMeta, headers: [String: String], renew: (@Sendable () async -> URL?)?) {
        self.remote = remote
        self.name = name
        self.renew = renew
        self.meta = meta
        self.headers = headers
        file = SmartCache.folder().appendingPathComponent("stream-\(meta.episodeId)-\(meta.translationId)-\(meta.quality).part")
        super.init()
        try? FileManager.default.removeItem(at: file)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        handle = try? FileHandle(forUpdating: file)
        let cfg = URLSessionConfiguration.default
        // Kodik's server goes silent at times: the piece is asked for again soon.
        cfg.timeoutIntervalForRequest = renew == nil ? 30 : 6
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        let ops = OperationQueue()
        ops.underlyingQueue = queue
        ops.maxConcurrentOperationCount = 1
        // A session each, or the pieces would share one connection.
        sessions = (0..<(renew == nil ? 1 : Self.most)).map { _ in URLSession(configuration: cfg, delegate: self, delegateQueue: ops) }
        session = sessions[0]
    }

    private func setActive(_ on: Bool) {
        queue.async { [self] in
            guard !retired, active != on else { return }
            active = on
            if on {
                startedAt = Date()
                if inParts { pump() } else { fill() }
            } else {
                for j in jobs.values where j.isFiller { cancel(j) }
            }
            updateFlag()
        }
    }

    private func retire() {
        queue.async { [self] in
            guard !retired else { return }
            retired = true
            active = false
            updateFlag()
            sessions.forEach { $0.invalidateAndCancel() }
            jobs = [:]
            for r in requests where !r.isFinished && !r.isCancelled { r.finishLoading(with: URLError(.cancelled)) }
            requests = []
            try? handle?.close()
            handle = nil
            if !complete { try? FileManager.default.removeItem(at: file) }
        }
    }

    private func updateFlag() {
        let v = active && !complete && !retired
        Self.lock.lock()
        fillingFlag = v
        Self.lock.unlock()
        tell()
    }

    /// A download of the same episode goes by what is saved here.
    private func tell() {
        let now = retired && !complete ? nil : total.map {
            Saved(file: file, start: available(from: 0) ?? 0, bytes: have.reduce(0) { $0 + Int64($1.count) },
                  total: $0, filling: fillingFlag)
        }
        Self.lock.lock()
        savedNow = now
        Self.lock.unlock()
        toldAt = Date()
        let id = meta.episodeId
        DispatchQueue.main.async { MainActor.assumeIsolated { DownloadManager.shared.streamMoved(id) } }
    }

    // MARK: The player's requests

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard !retired else { return false }
        requests.append(loadingRequest)
        pump()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        requests.removeAll { $0 === loadingRequest }
        // What was coming for it keeps coming for the file (or stops,
        // for a stream that isn't on screen).
        for j in jobs.values where j.owner === loadingRequest {
            j.owner = nil
            if !active { cancel(j) }
        }
    }

    /// Gives every waiting request what the file holds; asks the server
    /// for what it doesn't. A bounded slice per turn, so a cancel from the
    /// player gets in between.
    private func pump() {
        pumpQueued = false
        guard !retired else { return }
        var starving = false
        var wanted: [Int64] = []
        for r in requests where !r.isCancelled && !r.isFinished {
            guard let total else {
                let at = r.dataRequest?.currentOffset ?? 0
                if inParts {
                    wanted.append(at)
                } else if !coming(at, for: r) {
                    start(at: at, end: nil, owner: r)
                }
                starving = true
                continue
            }
            if let info = r.contentInformationRequest {
                info.contentType = UTType.mpeg4Movie.identifier
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard let d = r.dataRequest else {
                r.finishLoading()
                continue
            }
            let end = d.requestsAllDataToEndOfResource ? total : min(total, d.requestedOffset + Int64(d.requestedLength))
            var cur = d.currentOffset
            var sent: Int64 = 0
            while cur < end, sent < 4_000_000, let avail = available(from: cur) {
                let n = Int(min(avail, end - cur, 1_000_000))
                guard let data = read(at: cur, count: n), !data.isEmpty else { break }
                d.respond(with: data)
                cur += Int64(data.count)
                sent += Int64(data.count)
                front = cur
            }
            if cur >= end {
                r.finishLoading()
                continue
            }
            if sent >= 4_000_000 {
                schedulePump(after: 0.02)
                continue
            }
            if inParts {
                wanted.append(cur)
            } else if !coming(cur, for: r) {
                start(at: cur, end: end, owner: r)
            }
            starving = true
        }
        requests.removeAll { $0.isCancelled || $0.isFinished }
        if inParts { return fillParts(wanted) }
        // The player first: file-only fetches wait while it lacks bytes.
        for j in jobs.values where j.isFiller {
            if starving, !j.suspended {
                j.suspended = true
                j.task.suspend()
            } else if !starving, j.suspended {
                j.suspended = false
                j.task.resume()
            }
        }
        if !starving { fill() }
    }

    private func schedulePump(after: Double = 0) {
        guard !pumpQueued else { return }
        pumpQueued = true
        if after > 0 {
            queue.asyncAfter(deadline: .now() + after) { [self] in pump() }
        } else {
            queue.async { [self] in pump() }
        }
    }

    /// Whether a fetch already running brings this byte soon; a file-only
    /// fetch that does is given to the request.
    private func coming(_ at: Int64, for r: AVAssetResourceLoadingRequest) -> Bool {
        for j in jobs.values where j.next <= at && (j.end ?? .max) > at && at - j.next < 3_000_000 {
            if j.isFiller {
                j.owner = r
                if j.suspended {
                    j.suspended = false
                    j.task.resume()
                }
            }
            return true
        }
        return false
    }

    // MARK: The server

    private func start(at: Int64, end: Int64?, owner: AVAssetResourceLoadingRequest?, line: Int = 0) {
        var req = URLRequest(url: remote)
        req.setValue(end.map { "bytes=\(at)-\($0 - 1)" } ?? "bytes=\(at)-", forHTTPHeaderField: "Range")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let t = sessions[line].dataTask(with: req)
        if owner == nil, !inParts { t.priority = URLSessionTask.lowPriority }
        let j = Job(task: t, next: at, end: end, owner: owner)
        j.line = line
        jobs[ObjectIdentifier(t)] = j
        t.resume()
    }

    private func cancel(_ j: Job) {
        jobs[ObjectIdentifier(j.task)] = nil
        j.task.cancel()
    }

    /// The first gap of the file is fetched, one at a time, by the stream
    /// on screen only.
    private func fill() {
        guard !inParts, active, !complete, !retired, let total, Date() >= fillRetryAt,
              !jobs.values.contains(where: { $0.isFiller }) else { return }
        // A request of the player running to the end fills the file anyway.
        if jobs.values.contains(where: { !$0.isFiller && ($0.end ?? total) >= total }) { return }
        guard let gap = firstGap(total) else { return }
        noteFill()
        start(at: gap.lowerBound, end: gap.upperBound, owner: nil)
    }

    private func noteFill() {
        guard !loggedFill else { return }
        loggedFill = true
        let host = remote.host ?? "?"
        DispatchQueue.main.async { log("Текущая серия докачивается на телефон целиком (\(host))") }
    }

    // MARK: In pieces (Kodik)

    /// Hands out pieces to the free connections: small ones from each byte
    /// the player waits for, then, for the episode on screen, larger ones on
    /// from where it reads, then whatever is left out before that.
    private func fillParts(_ wanted: [Int64]) {
        guard !retired, !complete, !renewing, Date() >= fillRetryAt else { return }
        watchSilence(wanted.isEmpty)
        guard let total else {
            // The file's start, over all the connections; the first answer
            // tells the size.
            if jobs.isEmpty, let at = wanted.first {
                for i in 0..<Int64(connections) {
                    guard startPiece((at + i * Self.small / 2)..<(at + (i + 1) * Self.small / 2)) else { break }
                }
            }
            return
        }
        for w in wanted {
            // Nothing free for a byte waited for: the piece farthest from it goes.
            // What it had brought is in the file.
            let near = w..<(w + 8 * Self.small)
            while let piece = nextPiece(from: w, size: Self.small, total: total), near.contains(piece.lowerBound) {
                if jobs.count >= connections {
                    guard let far = jobs.values.filter({ j in !wanted.contains { ($0..<($0 + 8 * Self.small)).contains(j.next) } })
                        .max(by: { abs($0.next - w) < abs($1.next - w) }) else { return }
                    cancel(far)
                }
                guard startPiece(piece) else { return }
            }
        }
        guard active else { return }
        noteFill()
        while jobs.count < connections,
              let piece = nextPiece(from: front, size: Self.large, total: total) ?? nextPiece(from: 0, size: Self.large, total: total),
              startPiece(piece) {}
    }

    /// A server of Kodik's goes silent for half a minute at times, while a
    /// new link (another server, often) gives the file at once.
    private func watchSilence(_ calm: Bool) {
        if calm { return silentSince = nil }
        guard silentSince == nil else { return }
        silentSince = Date()
        queue.asyncAfter(deadline: .now() + Self.silence + 0.05) { [weak self] in
            guard let self, !self.retired, !self.renewing, let since = self.silentSince,
                  Date().timeIntervalSince(since) >= Self.silence else { return }
            self.renewLink(URLError(.timedOut))
        }
    }

    private func startPiece(_ r: Range<Int64>) -> Bool {
        let busy = Set(jobs.values.map(\.line))
        guard let line = sessions.indices.first(where: { !busy.contains($0) }) else { return false }
        start(at: r.lowerBound, end: r.upperBound, owner: nil, line: line)
        return true
    }

    /// The first stretch from here on that is neither in the file nor coming.
    private func nextPiece(from: Int64, size: Int64, total: Int64) -> Range<Int64>? {
        let taken = (have + jobs.values.compactMap { j in j.end.flatMap { $0 > j.next ? j.next..<$0 : nil } })
            .sorted { $0.lowerBound < $1.lowerBound }
        var at = from
        for r in taken where r.upperBound > at {
            if r.lowerBound > at { return at..<min(at + size, r.lowerBound) }
            at = r.upperBound
        }
        return at < total ? at..<min(at + size, total) : nil
    }

    /// A piece didn't come: it is asked for again, over a new link when this
    /// one is refused. After many in a row the player is told.
    private func partFailed(_ status: Int?, _ error: Error) {
        // The connections often fail together: that is one failure.
        guard !renewing, Date() >= fillRetryAt else { return }
        strikes += 1
        if status == 429 || status == 503, connections > 1 {
            connections = max(connections / 2, 1)
            let n = connections
            DispatchQueue.main.async { log("Kodik: сервер просит меньше соединений, теперь \(n)") }
        } else if let status, status >= 400, status < 500 {
            return renewLink(error)
        }
        guard strikes < 8 else { return giveUp(error) }
        fillRetryAt = Date().addingTimeInterval(1)
        queue.asyncAfter(deadline: .now() + 1.05) { [self] in pump() }
    }

    private func renewLink(_ error: Error) {
        guard !renewing, let renew else { return }
        guard renewals < 3 else { return giveUp(error) }
        renewals += 1
        renewing = true
        silentSince = nil
        for j in jobs.values { cancel(j) }
        let why = (error as? URLError)?.code == .timedOut ? "сервер молчит" : "ссылка больше не работает"
        DispatchQueue.main.async { log("Kodik: \(why), беру новую ссылку — серия идёт дальше") }
        Task { [weak self] in
            let new = await renew()
            self?.queue.async { [weak self] in
                guard let self, !self.retired else { return }
                self.renewing = false
                if let new { self.move(to: new) } else { self.partFailed(nil, error) }
            }
        }
    }

    /// The same file at another address.
    private func move(to url: URL) {
        guard inParts, !retired else { return }
        if url != remote {
            remote = url
            for j in jobs.values { cancel(j) }
        }
        strikes = 0
        fillRetryAt = .distantPast
        pump()
    }

    /// The player hears of it and opens Kodik's stream the plain way.
    private func giveUp(_ error: Error) {
        strikes = 0
        renewals = 0
        fillRetryAt = Date().addingTimeInterval(5)
        for r in requests where !r.isFinished && !r.isCancelled { r.finishLoading(with: error) }
        requests = []
        if active { queue.asyncAfter(deadline: .now() + 5.05) { [self] in pump() } }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let j = jobs[ObjectIdentifier(dataTask)], let http = response as? HTTPURLResponse else {
            return completionHandler(.cancel)
        }
        switch http.statusCode {
        case 206:
            let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            if inParts, let total, range.split(separator: "/").last.flatMap({ Int64($0) }) != total {
                // Another file: its bytes don't fit the ones here.
                cancel(j)
                completionHandler(.cancel)
                return giveUp(URLError(.badServerResponse))
            }
            if total == nil, let t = range.split(separator: "/").last.flatMap({ Int64($0) }) { total = t }
        case 200 where !inParts:
            // The whole file, from its first byte.
            if total == nil, http.expectedContentLength > 0 { total = http.expectedContentLength }
            j.next = 0
        default:
            jobs[ObjectIdentifier(dataTask)] = nil
            completionHandler(.cancel)
            // No pieces from this server: the plain way.
            if inParts, http.statusCode == 200 { return giveUp(URLError(.badServerResponse)) }
            fail(j, URLError(.badServerResponse), status: http.statusCode)
            return
        }
        completionHandler(.allow)
        schedulePump()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let j = jobs[ObjectIdentifier(dataTask)], let handle else { return }
        do {
            try handle.seek(toOffset: UInt64(j.next))
            try handle.write(contentsOf: data)
        } catch {
            return
        }
        add(j.next..<(j.next + Int64(data.count)))
        j.next += Int64(data.count)
        strikes = 0
        renewals = 0
        silentSince = nil
        // A file-only fetch that ran into bytes already here stops; the
        // next gap is taken.
        if j.isFiller, j.next < j.end ?? .max, let a = available(from: j.next), a > 0 {
            cancel(j)
        }
        if let r = j.owner { failures[ObjectIdentifier(r)] = nil }
        if Date().timeIntervalSince(toldAt) > 0.5 { tell() }
        checkComplete()
        schedulePump()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let j = jobs.removeValue(forKey: ObjectIdentifier(task)) else { return }
        if let error, (error as NSError).code != NSURLErrorCancelled {
            fail(j, error)
        }
        schedulePump()
    }

    /// A dropped answer: the player's request is asked again (three times),
    /// then given the error; a file-only fetch tries later.
    private func fail(_ j: Job, _ error: Error, status: Int? = nil) {
        if inParts { return partFailed(status, error) }
        guard let r = j.owner else {
            fillRetryAt = Date().addingTimeInterval(5)
            queue.asyncAfter(deadline: .now() + 5) { [self] in fill() }
            return
        }
        let id = ObjectIdentifier(r)
        let n = (failures[id] ?? 0) + 1
        failures[id] = n
        if n > 3 || (others && total == nil) {
            requests.removeAll { $0 === r }
            if !r.isFinished && !r.isCancelled { r.finishLoading(with: error) }
        } else {
            queue.asyncAfter(deadline: .now() + 1) { [self] in pump() }
        }
    }

    private func checkComplete() {
        guard !complete, let total, total > 0, have.count == 1, have[0] == 0..<total else { return }
        complete = true
        for j in jobs.values where j.isFiller { cancel(j) }
        if inParts { sessions.forEach { $0.finishTasksAndInvalidate() } }
        try? handle?.synchronize()
        let m = meta
        let name = "\(m.episodeId)-\(m.translationId)-\(m.quality).mp4"
        let target = SmartCache.folder().appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        // Renamed under the open handle, which keeps reading it.
        guard (try? FileManager.default.moveItem(at: file, to: target)) != nil else {
            updateFlag()
            return
        }
        file = target
        updateFlag()
        let secs = Int(Date().timeIntervalSince(startedAt))
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                log("Текущая серия \(m.episodeNumber) целиком на телефоне: \(ByteText.string(total)) за \(secs) с")
                SmartCache.shared.registerStream(m, file: name, size: total)
            }
        }
    }

    // MARK: The file

    private func available(from at: Int64) -> Int64? {
        for r in have where r.contains(at) { return r.upperBound - at }
        return nil
    }

    private func firstGap(_ total: Int64) -> Range<Int64>? {
        var at: Int64 = 0
        for r in have {
            if r.lowerBound > at { return at..<r.lowerBound }
            at = max(at, r.upperBound)
        }
        return at < total ? at..<total : nil
    }

    private func add(_ r: Range<Int64>) {
        var merged = r
        var out: [Range<Int64>] = []
        for x in have {
            if x.upperBound < merged.lowerBound || x.lowerBound > merged.upperBound {
                out.append(x)
            } else {
                merged = min(x.lowerBound, merged.lowerBound)..<max(x.upperBound, merged.upperBound)
            }
        }
        out.append(merged)
        have = out.sorted { $0.lowerBound < $1.lowerBound }
    }

    private func read(at: Int64, count: Int) -> Data? {
        guard let handle else { return nil }
        do {
            try handle.seek(toOffset: UInt64(at))
            return try handle.read(upToCount: count)
        } catch {
            return nil
        }
    }
}
