import XCTest
@testable import AnimeLib

/// One Piece's endings without a song: the logo sting, then a preview of
/// the next episode that is new every time. Real sound (the features of
/// the last 100 s of Shachiburi's files), marked by eye from the pictures.
final class PreviewStingTests: XCTestCase {
    func tail(_ n: Int) throws -> SkipDetector.Features {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("op-tail-\(n).bin")
        try TestData.data("op-tail-\(n)", "bin").write(to: url)
        return try XCTUnwrap(SkipDetector.Features.load(url))
    }

    func ending(_ n: Int) throws -> SkipSegment? {
        try SkipDetector.previewSting(tail(n), [tail(n - 1), tail(n + 1)])
    }

    /// Both neighbours hear the sting: "To be continued" is at 22:38.
    func testBothNeighbours() throws {
        let s = try XCTUnwrap(ending(300))
        XCTAssertEqual(s.kind, .ending)
        XCTAssertEqual(s.from, 22 * 60 + 38, accuracy: 3)
        XCTAssertEqual(s.to, 23 * 60 + 20, accuracy: 1, "to the end of the file")
    }

    /// Only one neighbour hears it, almost exactly: the logo at 23:21.
    func testOneNeighbourExactly() throws {
        let s = try XCTUnwrap(ending(700))
        XCTAssertEqual(s.from, 23 * 60 + 21, accuracy: 3)
        XCTAssertEqual(s.to, 23 * 60 + 55, accuracy: 1)
    }

    /// With a song earlier on, the preview after it is found as well.
    func testAfterTheSong() throws {
        let s = try XCTUnwrap(ending(1100))
        XCTAssertEqual(s.from, 23 * 60 + 16, accuracy: 3)
    }

    /// The sting heard in a single neighbour, but only roughly, isn't enough.
    func testOneRoughNeighbourIsNotEnough() throws {
        let target = try tail(1100)
        XCTAssertNil(SkipDetector.previewSting(target, [try tail(1099)]))
    }

    /// The preview is new every time: not kept as a piece to look for.
    func testComparedWithNeighboursFindsIt() throws {
        var notes: [String] = []
        let segs = SkipDetector.compare(try tail(700), [try tail(699), try tail(701)], part: .tail, notes: &notes)
        XCTAssertTrue(segs.contains { $0.kind == .ending && abs($0.from - (23 * 60 + 21)) < 3 }, "\(segs)")
    }
}
