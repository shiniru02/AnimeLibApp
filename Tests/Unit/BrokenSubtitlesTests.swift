import XCTest
@testable import AnimeLib

/// A subtitle file with an empty list of fields shows nothing, it doesn't
/// close the app.
final class BrokenSubtitlesTests: XCTestCase {
    func testEmptyFormatLine() {
        let text = "[Events]\nFormat:\nDialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Привет"
        XCTAssertTrue(SubtitleParser.parse(text, format: "ass").isEmpty)
    }
}
