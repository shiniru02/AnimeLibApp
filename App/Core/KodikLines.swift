import Foundation

/// Every request for a piece of a Kodik file goes through here. Its servers
/// answer a kept connection in a tenth of a second, but hold new ones for
/// five seconds and drop them when many are opened in a row: the video stood
/// still while the sound search or a download opened theirs. So all share a
/// few connections, kept open, opened one by one, and the player's pieces go first.
actor KodikLines {
    static let shared = KodikLines()

    /// What the player waits for; the sound the skips of the episode on
    /// screen are looked for in; the rest of that episode's file; the rest.
    enum Turn: Int, Sendable { case player, sound, episode, background }
    typealias Answer = (data: Data, http: HTTPURLResponse)
    typealias Send = @Sendable (URLRequest, Int) async throws -> Answer

    /// Given at once by the server; past that a connection is slowed down.
    static let piece: Int64 = 128_000
    static let count = 4
    /// The next connection is tried when the one before says nothing.
    private static let patience = 1.2
    /// It dropped a new connection: the open ones do, for so long. Tried at
    /// once again, it went on dropping them.
    private static let rest = 30.0
    /// Idle longer, the server has closed it.
    private static let keeps = 25.0

    private struct Line {
        var busy = false
        var since = Date.distantPast
        /// When it last answered; nil: not known to be open.
        var answered: Date?
        /// Answers, as far as is known now.
        var works: Bool { open && !(busy && Date().timeIntervalSince(since) > KodikLines.patience) }
        var open: Bool { answered.map { Date().timeIntervalSince($0) < KodikLines.keeps } ?? false }
    }
    private struct Ask {
        let id: UUID
        let request: URLRequest
        var turn: Turn
        let order: Int
        var go: CheckedContinuation<Answer, Error>?
        /// Connections it was given to, and those that answer still.
        var tried = 0
        var running = 0
        var triedAt = Date.distantPast
    }

    private var lines: [Line]
    private var asks: [UUID: Ask] = [:]
    private var order = 0
    private var nextOpening = Date.distantPast
    private var refusedAt = Date.distantPast
    private var wakeAt: Date?
    private let send: Send

    init(send: Send? = nil) {
        lines = Array(repeating: Line(), count: Self.count)
        if let send {
            self.send = send
        } else {
            // A session each: one would open as many connections as it likes.
            let sessions = (0..<Self.count).map { _ in
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 8
                cfg.httpMaximumConnectionsPerHost = 1
                cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
                cfg.urlCache = nil
                return URLSession(configuration: cfg)
            }
            self.send = { req, i in
                let (data, response) = try await sessions[i].data(for: req)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                return (data, http)
            }
        }
    }

    // MARK: Whose servers

    private static let lock = NSLock()
    private nonisolated(unsafe) static var hosts: Set<String> = []

    static func know(_ url: URL) {
        guard let host = url.host else { return }
        lock.withLock { _ = hosts.insert(host) }
    }

    static func serves(_ url: URL) -> Bool {
        lock.withLock { url.host.map(hosts.contains) ?? false }
    }

    // MARK: Asking

    /// A range of a file in pieces, one after another.
    func bytes(_ url: URL, _ range: Range<Int64>, headers: [String: String], turn: Turn) async throws -> Answer {
        var all = Data(), at = range.lowerBound
        while true {
            let to = min(at + Self.piece, range.upperBound)
            var req = URLRequest(url: url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.setValue("bytes=\(at)-\(to - 1)", forHTTPHeaderField: "Range")
            let a = try await get(req, turn: turn)
            guard a.http.statusCode == 206 else { return a }
            all += a.data
            at = to
            if at >= range.upperBound || a.data.count < Self.piece { return (all, a.http) }
        }
    }

    func get(_ request: URLRequest, turn: Turn, id: UUID = UUID()) async throws -> Answer {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                guard !Task.isCancelled else { return c.resume(throwing: CancellationError()) }
                order += 1
                asks[id] = Ask(id: id, request: request, turn: turn, order: order, go: c)
                pump()
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    /// The player waits for it now.
    func hurry(_ id: UUID) {
        guard asks[id] != nil else { return }
        asks[id]?.turn = .player
        pump()
    }

    /// Not needed any more; what is on its way comes to its end, or the
    /// connection would be lost.
    private func drop(_ id: UUID) {
        asks[id]?.go?.resume(throwing: CancellationError())
        asks[id] = nil
    }

    private func pump() {
        let now = Date()
        let waiting = asks.values.sorted { ($0.turn.rawValue, $0.order) < ($1.turn.rawValue, $1.order) }
        // The open connections first; one held up on a new connection takes one too.
        for a in waiting where a.running == 0 || (a.tried == 1 && now.timeIntervalSince(a.triedAt) > 0.5) {
            guard let i = lines.indices.first(where: { !lines[$0].busy && lines[$0].open }) else { break }
            run(a.id, on: i)
        }
        // More of them one by one, while there is something to ask. An open
        // one that went silent doesn't count: its piece is tried on a new one.
        guard let a = asks.values.filter({ $0.running == 0 }).min(by: { ($0.turn.rawValue, $0.order) < ($1.turn.rawValue, $1.order) })
                ?? (lines.contains(where: \.works) ? nil : waiting.first { $0.tried < 2 }),
              let i = lines.indices.first(where: { !lines[$0].busy && !lines[$0].open }) else { return }
        guard now >= nextOpening else { return wake(at: nextOpening) }
        if lines.contains(where: \.works) {
            guard now.timeIntervalSince(refusedAt) > Self.rest else { return wake(at: now.addingTimeInterval(Self.patience)) }
        } else if lines.filter({ $0.busy && !$0.open }).count > 1 {
            return
        }
        nextOpening = now.addingTimeInterval(Self.patience)
        run(a.id, on: i)
        wake(at: nextOpening)
    }

    private func wake(at date: Date) {
        if let wakeAt, wakeAt > Date(), wakeAt <= date { return }
        wakeAt = date
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(date.timeIntervalSinceNow, 0) * 1_000_000_000) + 10_000_000)
            pump()
        }
    }

    private func run(_ id: UUID, on i: Int) {
        guard let request = asks[id]?.request else { return }
        asks[id]?.tried += 1
        asks[id]?.running += 1
        asks[id]?.triedAt = Date()
        let new = !lines[i].open
        lines[i].busy = true
        lines[i].since = Date()
        // Looked at again once it could be silent.
        wake(at: Date().addingTimeInterval(Self.patience))
        Task {
            do {
                let a = try await send(request, i)
                lines[i].answered = Date()
                // One answered: the next may be opened.
                nextOpening = min(nextOpening, Date())
                asks[id]?.go?.resume(returning: a)
                asks[id] = nil
            } catch {
                if new { refusedAt = Date() }
                lines[i].answered = nil
                asks[id]?.running -= 1
                if let a = asks[id], a.running == 0 {
                    a.go?.resume(throwing: error)
                    asks[id] = nil
                }
            }
            lines[i].busy = false
            pump()
        }
    }
}

extension PartsFetcher {
    /// A whole file of Kodik's, for later.
    convenience init(kodik url: URL, file: URL, from: Int64, headers: [String: String]) {
        self.init(urls: [url], file: file, from: from, headers: headers, pieceSize: KodikLines.piece) { req, _ in
            let a = try await KodikLines.shared.get(req, turn: .background)
            return (a.data, a.http)
        }
    }
}
