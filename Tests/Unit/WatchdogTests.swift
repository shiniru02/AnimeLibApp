import XCTest
@testable import AnimeLib

/// «ЗАВИСАНИЕ» in the log is only for a real one, not for the app put away
/// by iOS for a few seconds.
final class WatchdogTests: XCTestCase {
    func testPutAwayIsNoFreeze() {
        XCTAssertEqual(MainWatchdog.look(gap: 4.4, slept: 4.4), .paused)
        XCTAssertEqual(MainWatchdog.look(gap: 120, slept: 120), .paused)
    }

    func testRealFreezeIsTold() {
        XCTAssertEqual(MainWatchdog.look(gap: 3.1, slept: 0.2), .frozen)
        XCTAssertEqual(MainWatchdog.look(gap: 0.4, slept: 0.2), .fine)
    }
}
