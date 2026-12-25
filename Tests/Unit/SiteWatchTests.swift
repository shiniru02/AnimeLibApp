import XCTest
@testable import AnimeLib

/// While the site is silent it is asked quietly, by one request for every
/// screen, and only while some screen waits (2.58.7).
@MainActor
final class SiteWatchTests: XCTestCase {
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var now: Int { lock.withLock { n } }
        func next() -> Int { lock.withLock { n += 1; return n } }
    }

    override func setUp() async throws {
        for _ in 0..<100 where !SiteSync.shared.online { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testAskedOnceForAllUntilItAnswers() async throws {
        let asked = Count()
        let watch = SiteWatch(every: 0.1) { asked.next() >= 3 }
        let screens = [UUID(), UUID(), UUID()]
        screens.forEach(watch.wait)
        for _ in 0..<100 where watch.answers == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(watch.answers, 1)
        XCTAssertEqual(asked.now, 3, "one request a turn, not one per screen")
        screens.forEach(watch.done)
        let n = asked.now
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(asked.now, n, "nobody waits: nothing is asked")
    }

    func testNotAskedAtOnce() async throws {
        let asked = Count()
        let watch = SiteWatch(every: 18) { _ = asked.next(); return true }
        let id = UUID()
        watch.wait(id)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(asked.now, 0)
        // The internet is back: at once.
        watch.askNow()
        for _ in 0..<50 where watch.answers == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(watch.answers, 1)
        watch.done(id)
    }

    func testRefusalIsNoSilence() {
        XCTAssertTrue(SiteWatch.isSilence(URLError(.timedOut)))
        XCTAssertTrue(SiteWatch.isSilence(APIError(status: 502, message: "")))
        XCTAssertFalse(SiteWatch.isSilence(URLError(.cancelled)))
        XCTAssertFalse(SiteWatch.isSilence(APIError(status: 404, message: "")))
        XCTAssertFalse(SiteWatch.isSilence(APIError(status: 429, message: "")))
    }
}
