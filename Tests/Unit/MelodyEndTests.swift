import XCTest
@testable import AnimeLib

/// A known opening found by its remembered tune. Real sound of One Piece
/// (Shachiburi): 1100 and 1101 open with the same song, 0:00–1:39.
final class MelodyEndTests: XCTestCase {
    func features(_ name: String) throws -> SkipDetector.Features {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).bin")
        try TestData.data(name, "bin").write(to: url)
        return try XCTUnwrap(SkipDetector.Features.load(url))
    }

    /// The tune was remembered with a minute of what followed the song
    /// (1100, 0:00–2:39): the end is where 1101's sound stops matching it,
    /// not the start plus the tune's length.
    func testEndIsHeardNotTheTunesLength() throws {
        let tune = SkipDetector.Pattern(kind: .opening, features: try features("op-melody-tail"))
        let hit = try XCTUnwrap(SkipDetector.matchMelody([tune], in: try features("op-head-1101")))
        XCTAssertEqual(hit.from, 0, accuracy: 2)
        XCTAssertEqual(hit.to, 99, accuracy: 5, "\(SkipDetector.describe([hit]))")
    }
}
