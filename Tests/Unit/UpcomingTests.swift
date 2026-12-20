import XCTest
@testable import AnimeLib

/// «Серия 12 · Сегодня в 11:00» under the list: only while it is still to come.
final class UpcomingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_769_800)

    private func episodes(_ numbers: [String]) throws -> [Episode] {
        try numbers.enumerated().map { i, n in
            try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(i + 1),"number":"\#(n)"}"#.utf8)), index: i))
        }
    }

    private func coming(_ number: Int?, hours: Double, _ numbers: [String]) throws -> Bool {
        UpcomingRule.isComing((now.addingTimeInterval(hours * 3600), number), episodes: try episodes(numbers), now: now)
    }

    func testEpisodeAlreadyOutIsNotComing() throws {
        // «Ао Аси 2»: the 12th was out, Kiku still named it, at 11:00 today.
        XCTAssertFalse(try coming(12, hours: -4.5, ["11", "12"]))
        // Out ahead of its time too.
        XCTAssertFalse(try coming(12, hours: 3, ["11", "12"]))
    }

    func testPassedTimeIsNotShown() throws {
        XCTAssertFalse(try coming(13, hours: -0.1, ["11", "12"]))
        XCTAssertFalse(try coming(nil, hours: -0.1, ["11", "12"]))
    }

    /// The caption «12 эп. · сегодня» on a cover in the feed.
    func testFeedCaption() {
        func coming(_ number: Int?, hours: Double, newest: String?) -> Bool {
            UpcomingRule.isComing(NextAir(at: now.addingTimeInterval(hours * 3600), number: number), newest: newest, now: now)
        }
        XCTAssertFalse(coming(12, hours: -4.5, newest: "12"))
        XCTAssertFalse(coming(12, hours: 3, newest: "12"), "out ahead of its time")
        XCTAssertFalse(coming(12, hours: -0.1, newest: nil), "its time has passed")
        XCTAssertTrue(coming(13, hours: 24, newest: "12"))
        XCTAssertTrue(coming(13, hours: 24, newest: nil))
        XCTAssertTrue(coming(nil, hours: 24, newest: "12"))
    }

    /// «Ван-Пис»: stopped on the 768th of 1180, the 1181st is no news.
    func testOnlyWhoCaughtUpWaitsForTheNext() {
        XCTAssertFalse(UpcomingRule.caughtUp(at: 767, of: 1180))
        XCTAssertFalse(UpcomingRule.caughtUp(at: 9, of: 12))
        XCTAssertTrue(UpcomingRule.caughtUp(at: 10, of: 12))
        XCTAssertTrue(UpcomingRule.caughtUp(at: 11, of: 12))
        XCTAssertTrue(UpcomingRule.caughtUp(at: 0, of: 1))
    }

    func testEpisodeStillToComeIsShown() throws {
        XCTAssertTrue(try coming(13, hours: 24, ["11", "12"]))
        XCTAssertTrue(try coming(nil, hours: 24, ["11", "12"]))
        XCTAssertTrue(try coming(1, hours: 24, []))
        // Numbers going on from an earlier season are not taken for it.
        XCTAssertTrue(try coming(12, hours: 24, ["25", "26"]))
    }
}
