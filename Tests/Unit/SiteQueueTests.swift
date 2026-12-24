import XCTest
@testable import AnimeLib

/// Requests to the site: few at once, screens first, nothing asked twice,
/// and a 429 («too many requests») is waited out instead of shown.
final class SiteQueueTests: XCTestCase {
    /// What was sent, in order, and how many at once.
    private actor Site {
        var sent: [String] = []
        var now = 0, most = 0
        private var gates: [CheckedContinuation<Void, Never>] = []
        private var open = false

        func answer(_ name: String, gated: Bool = false, _ a: SiteQueue.Answer = .init(data: Data(), status: 200)) async -> SiteQueue.Answer {
            sent.append(name)
            now += 1
            most = max(most, now)
            if gated, !open { await withCheckedContinuation { gates.append($0) } } else { await Task.yield() }
            now -= 1
            return a
        }
        func release() {
            open = true
            gates.forEach { $0.resume() }
            gates = []
        }
    }

    /// Time that only moves when the queue sleeps.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 0)
        private var list: [Double] = []
        var slept: [Double] { lock.withLock { list } }
        var now: Date { lock.withLock { t } }
        func sleep(_ s: Double) { lock.withLock { t += s; list.append(s) } }
    }

    private func queue(_ clock: Clock, limit: Int = 5, backgroundLimit: Int = 2) -> SiteQueue {
        SiteQueue(limit: limit, backgroundLimit: backgroundLimit, now: { clock.now }, sleep: { clock.sleep($0) })
    }

    private func until(_ what: String, _ ok: () async -> Bool) async {
        for _ in 0..<2000 {
            if await ok() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("never happened: \(what)")
    }

    func testOnlyAFewAtOnce() async throws {
        let site = Site(), q = queue(Clock())
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<40 {
                g.addTask { _ = try await q.run(key: "\(i)", priority: i % 2 == 0 ? .screen : .background) { await site.answer("\(i)") } }
            }
            try await g.waitForAll()
        }
        let most = await site.most, count = await site.sent.count
        XCTAssertLessThanOrEqual(most, 5)
        XCTAssertEqual(count, 40)
    }

    func testScreenGoesBeforeBackground() async throws {
        let site = Site(), q = queue(Clock(), limit: 1, backgroundLimit: 1)
        async let first = q.run(key: "first", priority: .background) { await site.answer("first", gated: true) }
        await until("first sent") { await site.sent == ["first"] }
        async let back = q.run(key: "back", priority: .background) { await site.answer("back") }
        try await Task.sleep(nanoseconds: 20_000_000)
        async let page = q.run(key: "page", priority: .screen) { await site.answer("page") }
        try await Task.sleep(nanoseconds: 20_000_000)
        await site.release()
        _ = try await (first, back, page)
        let sent = await site.sent
        XCTAssertEqual(sent, ["first", "page", "back"])
    }

    func testSameQuestionIsAskedOnce() async throws {
        let site = Site(), q = queue(Clock())
        async let a = q.run(key: "x", priority: .background) { await site.answer("x", gated: true) }
        await until("sent") { await site.sent.count == 1 }
        async let b = q.run(key: "x", priority: .screen) { await site.answer("x", gated: true) }
        try await Task.sleep(nanoseconds: 20_000_000)
        await site.release()
        _ = try await (a, b)
        let sent = await site.sent
        XCTAssertEqual(sent, ["x"])
    }

    func testRefusalIsWaitedOutLongerEachTime() async throws {
        let clock = Clock(), q = queue(clock), count = Count()
        let a = try await q.run(key: "x", priority: .screen) {
            await count.next() < 4 ? .init(data: Data(), status: 429) : .init(data: Data("ok".utf8), status: 200)
        }
        XCTAssertEqual(a.status, 200)
        XCTAssertEqual(clock.slept.map { $0.rounded() }, [2, 4, 8])
    }

    func testWaitsAsLongAsTheSiteSays() async throws {
        let clock = Clock(), q = queue(clock), count = Count()
        _ = try await q.run(key: "x", priority: .screen) {
            await count.next() < 2 ? .init(data: Data(), status: 429, retryAfter: 17) : .init(data: Data(), status: 200)
        }
        XCTAssertEqual(clock.slept.map { $0.rounded() }, [17])
    }

    func testImpatientGetsTheRefusalAtOnce() async throws {
        let clock = Clock(), q = queue(clock)
        let a = try await q.run(key: "x", priority: .screen, patient: false) { .init(data: Data(), status: 429) }
        XCTAssertEqual(a.status, 429)
        XCTAssertEqual(clock.slept, [])
    }

    /// With few requests left this minute the page opens, the background waits.
    func testReserveIsKeptForScreens() async throws {
        let clock = Clock(), q = queue(clock)
        _ = try await q.run(key: "a", priority: .screen) { .init(data: Data(), status: 200, left: 20) }
        _ = try await q.run(key: "b", priority: .screen) { .init(data: Data(), status: 200, left: 19) }
        XCTAssertEqual(clock.slept, [])
        _ = try await q.run(key: "c", priority: .background) { .init(data: Data(), status: 200, left: 99) }
        XCTAssertEqual(clock.slept.map { $0.rounded() }, [60])
    }

    func testClosedScreenDropsItsRequest() async throws {
        let site = Site(), q = queue(Clock(), limit: 1)
        async let first = q.run(key: "first", priority: .screen) { await site.answer("first", gated: true) }
        await until("first sent") { await site.sent.count == 1 }
        let gone = Task { try await q.run(key: "gone", priority: .screen) { await site.answer("gone") } }
        try await Task.sleep(nanoseconds: 20_000_000)
        gone.cancel()
        let r = await gone.result
        XCTAssertThrowsError(try r.get())
        await site.release()
        _ = try await first
        let sent = await site.sent
        XCTAssertEqual(sent, ["first"])
    }

    /// A row scrolled away and back: its question already sent is not sent
    /// again and again.
    func testRowComingBackDoesNotAskAgain() async throws {
        let site = Site(), q = queue(Clock())
        for _ in 0..<3 {
            let row = Task { try await q.run(key: "episode", priority: .background) {
                let a = await site.answer("episode", gated: true)
                try Task.checkCancellation()
                return a
            } }
            await until("sent") { await !site.sent.isEmpty }
            try await Task.sleep(nanoseconds: 20_000_000)
            row.cancel()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        async let last = q.run(key: "episode", priority: .background) { await site.answer("episode") }
        try await Task.sleep(nanoseconds: 20_000_000)
        await site.release()
        _ = try await last
        let sent = await site.sent
        XCTAssertEqual(sent, ["episode"])
    }

    private actor Count {
        private var n = 0
        func next() -> Int { n += 1; return n }
    }
}
