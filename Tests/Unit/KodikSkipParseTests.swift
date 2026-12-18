import XCTest
@testable import AnimeLib

/// The opening and ending marks on a Kodik player page.
final class KodikSkipParseTests: XCTestCase {
    private func page(_ marks: String) -> String {
        #"<script>$(function(){ parseSkipButton("\#(marks)"); });</script>"#
    }

    func testSavedPage() throws {
        let html = try TestData.text("kodik-page", "html")
        let segs = OpenSkips.parseKodikHTML(html, duration: 1440)
        XCTAssertEqual(segs, [
            SkipSegment(kind: .opening, from: 90, to: 180),
            SkipSegment(kind: .ending, from: 1290, to: 1380),
        ])
    }

    func testNoMarks() {
        XCTAssertEqual(OpenSkips.parseKodikHTML("<html><body>player</body></html>", duration: 1440), [])
        XCTAssertEqual(OpenSkips.parseKodikHTML(page(""), duration: 1440), [])
        XCTAssertEqual(OpenSkips.parseKodikHTML(page("   "), duration: 1440), [])
        XCTAssertEqual(OpenSkips.parseKodikHTML(#"parseSkipButton("1:30-3:00"#, duration: 1440), [],
                       "no closing quote")
    }

    func testHoursAndPlainSeconds() {
        let segs = OpenSkips.parseKodikHTML(page("0:01:30-0:03:00,1290-1380"), duration: 1440)
        XCTAssertEqual(segs, [
            SkipSegment(kind: .opening, from: 90, to: 180),
            SkipSegment(kind: .ending, from: 1290, to: 1380),
        ])
    }

    func testTooShortAndBrokenPartsAreSkipped() {
        let segs = OpenSkips.parseKodikHTML(page("1:00-1:04,abc,2-,1:30-3:00,5:00-4:00"), duration: 1440)
        XCTAssertEqual(segs, [SkipSegment(kind: .opening, from: 90, to: 180)])
    }

    func testCloseMarksJoin() {
        // Up to 3 s apart: one piece to skip.
        let segs = OpenSkips.parseKodikHTML(page("1:30-3:00,3:02-3:30"), duration: 1440)
        XCTAssertEqual(segs, [SkipSegment(kind: .opening, from: 90, to: 210)])
    }

    func testEndingByPlaceInTheEpisode() {
        // From 45 % of the episode on, a mark is the ending.
        XCTAssertEqual(OpenSkips.parseKodikHTML(page("10:48-12:00"), duration: 1440).first?.kind, .ending)
        XCTAssertEqual(OpenSkips.parseKodikHTML(page("10:47-12:00"), duration: 1440).first?.kind, .opening)
        // Length not known yet: a 1400 s episode is assumed.
        XCTAssertEqual(OpenSkips.parseKodikHTML(page("10:30-12:00"), duration: 0).first?.kind, .ending)
        XCTAssertEqual(OpenSkips.parseKodikHTML(page("10:29-12:00"), duration: 0).first?.kind, .opening)
    }
}
