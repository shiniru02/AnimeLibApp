import Foundation

/// Who asks the site: what the user is looking at, or the app getting
/// something ready. Set for a whole piece of work with `background { }`.
enum SitePriority: Sendable {
    case screen, background

    @TaskLocal static var current: SitePriority = .screen

    /// Every request made inside yields to the ones a screen waits for.
    static func background<T>(_ work: () async throws -> T) async rethrows -> T {
        try await $current.withValue(.background, operation: work)
    }
}

/// Every request to the site goes through here. The site allows 100 a minute
/// and says how many are left; over that it answers 429 to everything, the
/// page the user opens too. So only a few go at once, the same question is
/// asked once, and background work stops while there is a reserve left.
actor SiteQueue {
    static let shared = SiteQueue()

    struct Answer: Sendable {
        var data: Data
        var status: Int
        /// How many requests the site still allows in this minute.
        var left: Int?
        var retryAfter: Double?
    }
    typealias Send = @Sendable () async throws -> Answer
    typealias Sleep = @Sendable (Double) async throws -> Void

    private struct Waiter {
        let id: Int
        let go: CheckedContinuation<Void, Error>
    }
    private struct Call {
        let task: Task<Answer, Error>
        var callers: Int
    }

    private let limit: Int
    private let backgroundLimit: Int
    /// Kept for the screens: with fewer left, background work waits.
    private let reserve: Int
    private let window: Double
    private let tries: Int
    private let sleep: Sleep
    private let now: @Sendable () -> Date

    private var lastId = 0
    private var priority: [Int: SitePriority] = [:]
    private var running: [Int: SitePriority] = [:]
    private var waiting: [Waiter] = []
    private var calls: [Int: Call] = [:]
    private var byKey: [String: Int] = [:]

    private var left: Int?
    private var windowStart: Date?
    /// After a 429 nothing goes out until then.
    private var pausedUntil: Date?
    private var refusals = 0
    private var wakeAt: Date?
    private var holdLogged = false

    init(limit: Int = 5, backgroundLimit: Int = 2, reserve: Int = 25, window: Double = 60, tries: Int = 5,
         now: @escaping @Sendable () -> Date = { Date() },
         sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.limit = limit
        self.backgroundLimit = backgroundLimit
        self.reserve = reserve
        self.window = window
        self.tries = tries
        self.now = now
        self.sleep = sleep
    }

    /// `key`: the same question already on its way is waited for, not asked
    /// again; a screen joining a background one moves it to the front.
    /// No key: a change on the site, sent on its own.
    /// `patient` false: a 429 comes back at once (there is something to show).
    func run(key: String?, priority p: SitePriority, patient: Bool = true, send: @escaping Send) async throws -> Answer {
        guard let key else {
            // What is asked after a change must not get the answer from before it.
            byKey.removeAll()
            defer { byKey.removeAll() }
            return try await perform(newId(p), patient: patient, send: send)
        }
        let id: Int
        if let known = byKey[key], calls[known] != nil {
            id = known
            calls[id]?.callers += 1
            if p == .screen, priority[id] == .background {
                priority[id] = .screen
                pump()
            }
        } else {
            id = newId(p)
            byKey[key] = id
            calls[id] = Call(task: Task { try await self.perform(id, patient: patient, send: send) }, callers: 1)
        }
        guard let task = calls[id]?.task else { throw URLError(.cancelled) }
        defer {
            calls[id] = nil
            if byKey[key] == id { byKey[key] = nil }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.leave(id) }
        }
    }

    private func newId(_ p: SitePriority) -> Int {
        lastId += 1
        priority[lastId] = p
        return lastId
    }

    /// A screen went away: its request is dropped once nobody waits for it.
    /// A background one already sent comes to its end: the answer is kept,
    /// while a dropped one was sent again each time its row came back.
    private func leave(_ id: Int) {
        guard var call = calls[id] else { return }
        call.callers -= 1
        calls[id] = call
        guard call.callers <= 0, running[id] != .background else { return }
        call.task.cancel()
        calls[id] = nil
        byKey = byKey.filter { $0.value != id }
    }

    private func perform(_ id: Int, patient: Bool, send: Send) async throws -> Answer {
        defer { priority[id] = nil }
        var attempt = 1
        while true {
            try await acquire(id)
            let sentAt = now()
            let answer: Answer
            do {
                answer = try await send()
            } catch {
                release(id)
                throw error
            }
            note(answer, sentAt: sentAt)
            release(id)
            guard answer.status == 429, patient, attempt < tries else { return answer }
            attempt += 1
        }
    }

    /// Learns from an answer how many requests are left, and after a 429
    /// how long to keep quiet: as the site asks, else longer each time.
    private func note(_ a: Answer, sentAt: Date) {
        let t = now()
        if let left = a.left {
            // More left than before: a new minute began.
            if windowStart == nil || left > (self.left ?? left) + 5 { windowStart = sentAt }
            self.left = left
        }
        if a.status == 429 {
            // Several refused together count as one refusal.
            if let until = pausedUntil, sentAt < until { return }
            refusals += 1
            let wait = min(max(a.retryAfter ?? pow(2, Double(refusals)), 1), window)
            pausedUntil = t.addingTimeInterval(wait)
            log("Сайт просит подождать (429), все запросы ждут \(Int(wait.rounded())) с")
        } else if pausedUntil.map({ sentAt >= $0 }) ?? true {
            refusals = 0
        }
    }

    // MARK: Turns

    private func acquire(_ id: Int) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    c.resume(throwing: URLError(.cancelled))
                    return
                }
                waiting.append(Waiter(id: id, go: c))
                pump()
            }
        } onCancel: {
            Task { await self.drop(id) }
        }
    }

    private func drop(_ id: Int) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).go.resume(throwing: URLError(.cancelled))
    }

    private func release(_ id: Int) {
        running[id] = nil
        pump()
    }

    /// Lets the next ones go: those a screen waits for first.
    private func pump() {
        guard !waiting.isEmpty else { return }
        let t = now()
        if let until = pausedUntil, until > t {
            wake(at: until)
            return
        }
        while running.count < limit, let i = waiting.firstIndex(where: { priority[$0.id] != .background }) {
            start(i)
        }
        guard waiting.contains(where: { priority[$0.id] == .background }) else { return }
        if let left, left < reserve, let end = windowStart?.addingTimeInterval(window), end > t {
            if !holdLogged {
                holdLogged = true
                log("Сайт разрешит ещё \(left) запросов в эту минуту, фоновые ждут \(Int(end.timeIntervalSince(t).rounded(.up))) с")
            }
            wake(at: end)
            return
        }
        holdLogged = false
        while running.count < limit, running.values.filter({ $0 == .background }).count < backgroundLimit,
              let i = waiting.firstIndex(where: { priority[$0.id] == .background }) {
            start(i)
        }
    }

    private func start(_ i: Int) {
        let w = waiting.remove(at: i)
        running[w.id] = priority[w.id] ?? .screen
        w.go.resume()
    }

    private func wake(at date: Date) {
        if let wakeAt, wakeAt <= date, wakeAt > now() { return }
        wakeAt = date
        let delay = max(date.timeIntervalSince(now()), 0) + 0.05
        Task {
            try? await sleep(delay)
            if self.wakeAt == date { self.wakeAt = nil }
            self.pump()
        }
    }
}

/// The site's last answers about titles and episodes, for this launch:
/// background work asks again only after a while, and when the site refuses
/// (429) the screen shows what came last instead of an error.
final class SiteAnswers: @unchecked Sendable {
    static let fresh: Double = 600
    private let lock = NSLock()
    private var items: [String: (at: Date, data: Data)] = [:]

    /// Titles and episode lists only: not what the user changes themself.
    static func keeps(_ path: String) -> Bool {
        !path.hasSuffix("/bookmark") && (path == "/episodes" || path.hasPrefix("/episodes/") || path.hasPrefix("/anime/"))
    }

    func get(_ key: String, maxAge: Double? = nil) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let e = items[key] else { return nil }
        if let maxAge, Date().timeIntervalSince(e.at) > maxAge { return nil }
        return e.data
    }

    func set(_ key: String, _ data: Data) {
        lock.lock(); defer { lock.unlock() }
        if items.count >= 200, let oldest = items.min(by: { $0.value.at < $1.value.at })?.key { items[oldest] = nil }
        items[key] = (Date(), data)
    }
}
