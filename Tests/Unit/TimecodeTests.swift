import XCTest
@testable import AnimeLib

/// "12:40" and "1:02:03" both ways, as the site and the player write them.
final class TimecodeTests: XCTestCase {
    func testSecondsFromSiteText() {
        XCTAssertEqual(Timecode.seconds("01:02:03"), 3723)
        XCTAssertEqual(Timecode.seconds("1:02:03"), 3723)
        XCTAssertEqual(Timecode.seconds("12:40"), 760)
        XCTAssertEqual(Timecode.seconds("45"), 45)
        XCTAssertEqual(Timecode.seconds("00:00"), 0)
    }

    func testSecondsFromNothing() {
        XCTAssertEqual(Timecode.seconds(nil), 0)
        XCTAssertEqual(Timecode.seconds(""), 0)
        // A broken part counts as zero, the rest still reads.
        XCTAssertEqual(Timecode.seconds("ab:10"), 10)
    }

    func testSiteText() {
        XCTAssertEqual(Timecode.site(3723), "01:02:03")
        XCTAssertEqual(Timecode.site(760), "12:40")
        XCTAssertEqual(Timecode.site(59.9), "00:59")
        XCTAssertEqual(Timecode.site(0), "00:00")
        XCTAssertEqual(Timecode.site(36000), "10:00:00")
    }

    func testSiteTextNeverBreaks() {
        XCTAssertEqual(Timecode.site(-5), "00:00")
        XCTAssertEqual(Timecode.site(.infinity), "00:00")
        XCTAssertEqual(Timecode.site(-.infinity), "00:00")
        XCTAssertEqual(Timecode.site(.nan), "00:00")
    }

    func testDisplay() {
        XCTAssertEqual(Timecode.display(3723), "1:02:03")
        XCTAssertEqual(Timecode.display(760), "12:40")
        XCTAssertEqual(Timecode.display(5), "0:05")
        XCTAssertEqual(Timecode.display(3599), "59:59")
        XCTAssertEqual(Timecode.display(3600), "1:00:00")
    }

    func testDisplayNeverBreaks() {
        XCTAssertEqual(Timecode.display(.infinity), "0:00")
        XCTAssertEqual(Timecode.display(.nan), "0:00")
        XCTAssertEqual(Timecode.display(-1), "0:00")
    }

    func testSiteTextReadsBack() {
        for t in [0.0, 1, 59, 60, 61, 760, 3599, 3600, 3723, 86_399] {
            XCTAssertEqual(Timecode.seconds(Timecode.site(t)), t, "\(t)")
        }
        // Parts of a second are dropped, never rounded up.
        XCTAssertEqual(Timecode.seconds(Timecode.site(100.9)), 100)
    }
}
