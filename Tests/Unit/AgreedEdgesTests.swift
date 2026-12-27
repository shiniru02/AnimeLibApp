import XCTest
@testable import AnimeLib

/// «Чёрный клевер 2» 13 (2.59.4): episode 11 shares the opening 0:00–1:28,
/// episode 12 only 0:03–0:47; the two ends were averaged and the opening
/// ended at 1:08, mid-song. «Ван-Пис» 828: 0:00–2:01 instead of 2:44 the same way.
/// Nor the farther end: 838 retells the start of 837 right after the song,
/// and 837's opening ended at 2:53, not 2:44.
final class AgreedEdgesTests: XCTestCase {
    private func op(_ from: Double, _ to: Double) -> SkipSegment { SkipSegment(kind: .opening, from: from, to: to) }

    func testPieceOfTheSongDoesNotCutIt() throws {
        let s = try XCTUnwrap(SkipDetector.agree([[op(0, 88)], [op(3, 47)]], scores: [[0.90], [0.83]]))
        XCTAssertEqual(s.to, 88, accuracy: 0.5)
        XCTAssertLessThanOrEqual(s.from, 3)
    }

    func testOnePieceNeighbourCutByTheWindow() throws {
        let s = try XCTUnwrap(SkipDetector.agree([[op(0, 164)], [op(16, 61)]], scores: [[0.97], [0.90]], requirePairForShort: 55))
        XCTAssertEqual(s.to, 164, accuracy: 0.5)
    }

    func testCloseEndsAreAveraged() throws {
        let s = try XCTUnwrap(SkipDetector.agree([[op(0, 88)], [op(1, 87)]]))
        XCTAssertEqual(s.from, 0.5, accuracy: 0.01)
        XCTAssertEqual(s.to, 87.5, accuracy: 0.01)
    }

    func testMostNeighboursDecide() throws {
        let s = try XCTUnwrap(SkipDetector.agree([[op(0, 150)], [op(0, 120)], [op(1, 121)]]))
        XCTAssertEqual(s.to, 120.5, accuracy: 0.01)
        XCTAssertEqual(s.from, 0, accuracy: 0.6)
    }

    func testNextEpisodesRetellingIsNotTheSong() throws {
        let s = try XCTUnwrap(SkipDetector.agree([[op(19, 163)], [op(0, 173)]], scores: [[0.97], [0.91]], requirePairForShort: 55))
        XCTAssertEqual(s.to, 163, accuracy: 0.5)
        XCTAssertEqual(s.from, 0, accuracy: 0.5, "the start isn't lost")
    }

    func testWithoutScoresTheOuterEdgeStays() throws {
        let s = try XCTUnwrap(SkipDetector.agree([[op(3, 47)], [op(0, 88)]]))
        XCTAssertEqual(s.to, 88, accuracy: 0.5)
    }
}
