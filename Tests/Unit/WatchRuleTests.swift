import XCTest
@testable import AnimeLib

/// When an episode counts as watched: once only the ending is left.
final class WatchRuleTests: XCTestCase {
    private let episode: Double = 1440  // 24 minutes

    func testHalfAMinuteBeforeTheEnding() {
        let ending: Double = 1290
        XCTAssertTrue(WatchRule.isFinished(position: ending - 30, duration: episode, endingStart: ending))
        XCTAssertFalse(WatchRule.isFinished(position: ending - 31, duration: episode, endingStart: ending))
        XCTAssertTrue(WatchRule.isFinished(position: ending + 10, duration: episode, endingStart: ending))
    }

    func testWithoutEndingTheLast90Seconds() {
        XCTAssertTrue(WatchRule.isFinished(position: episode - 90, duration: episode))
        XCTAssertFalse(WatchRule.isFinished(position: episode - 91, duration: episode))
        XCTAssertTrue(WatchRule.isFinished(position: episode, duration: episode))
    }

    func testShortEpisodes() {
        // 3 minutes: 8 % is 14 s, so the last 20 s count.
        XCTAssertTrue(WatchRule.isFinished(position: 160, duration: 180))
        XCTAssertFalse(WatchRule.isFinished(position: 159, duration: 180))
        // 10 minutes: 8 % is 48 s.
        XCTAssertTrue(WatchRule.isFinished(position: 552, duration: 600))
        XCTAssertFalse(WatchRule.isFinished(position: 551, duration: 600))
    }

    func testEndingBeforeTheMiddleIsIgnored() {
        // A mark in the first half can't be the ending: the 90 s rule applies.
        XCTAssertFalse(WatchRule.isFinished(position: 600, duration: episode, endingStart: 600))
        XCTAssertFalse(WatchRule.isFinished(position: 720, duration: episode, endingStart: 720))
        XCTAssertTrue(WatchRule.isFinished(position: episode - 90, duration: episode, endingStart: 600))
    }

    func testEndingAtOrAfterTheEndIsIgnored() {
        XCTAssertFalse(WatchRule.isFinished(position: episode - 100, duration: episode, endingStart: episode))
        XCTAssertTrue(WatchRule.isFinished(position: episode - 90, duration: episode, endingStart: episode + 50))
    }

    func testNothingWatchedOrNoLength() {
        XCTAssertFalse(WatchRule.isFinished(position: 0, duration: episode))
        XCTAssertFalse(WatchRule.isFinished(position: 0, duration: episode, endingStart: 1))
        XCTAssertFalse(WatchRule.isFinished(position: 500, duration: 0))
        XCTAssertFalse(WatchRule.isFinished(position: 500, duration: -1))
    }

    func testProgressUsesTheRule() {
        let p = EpisodeProgress(position: 1270, duration: episode, endingStart: 1290)
        XCTAssertTrue(p.finished)
        XCTAssertTrue(p.watched)
        let unmarked = EpisodeProgress(position: 100, duration: episode, seen: false)
        XCTAssertTrue(unmarked.unmarked)
        XCTAssertFalse(unmarked.watched)
        let seen = EpisodeProgress(position: 100, duration: episode, seen: true)
        XCTAssertTrue(seen.watched)
    }
}
