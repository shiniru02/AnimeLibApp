import XCTest
@testable import AnimeLib

/// «Not longer than» holds even for work that doesn't stop when told to:
/// an episode opened for up to 15 s while a slow site was asked for the spot.
final class WaitingLimitTests: XCTestCase {
    func testLimitHoldsForWorkThatGoesOn() async {
        let slow = Task { try? await Task.sleep(nanoseconds: 4_000_000_000) }
        let began = Date()
        let r: Void? = await withTimeout(0.3) { await slow.value }
        XCTAssertNil(r)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.5)
    }

    func testAnswerInTimeIsGivenAtOnce() async {
        let began = Date()
        let r = await withTimeout(5) { 7 }
        XCTAssertEqual(r, 7)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
    }

    func testLateWorkIsToldToStop() async {
        let stopped = expectation(description: "told to stop")
        _ = await withTimeout(0.2) {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if Task.isCancelled { stopped.fulfill() }
        }
        await fulfillment(of: [stopped], timeout: 1)
    }
}
