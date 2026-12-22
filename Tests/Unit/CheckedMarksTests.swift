import XCTest
@testable import AnimeLib

/// Another release's marks are taken only where this file's own sound says
/// it is cut the same, moved as much. One Piece, Shachiburi.
final class CheckedMarksTests: XCTestCase {
    private func seg(_ k: SkipSegment.Kind, _ a: Double, _ b: Double, _ src: String? = nil) -> SkipSegment {
        SkipSegment(kind: k, from: a, to: b, hint: src == nil ? nil : true, source: src ?? "звук")
    }

    private func run(_ ours: [SkipSegment], _ bases: [SkipSegment], length: Double) -> [SkipSegment] {
        PlayerModel.withChecked(ours, PlayerModel.verified(bases, by: ours, length: length))
    }

    /// 300: the opening ends 3 s earlier than AniSkip's: its recap moves too.
    func testRecapAfterTheOpening() {
        let out = run([seg(.opening, 0, 158), seg(.ending, 1358, 1400)],
                      [seg(.opening, 14, 161, "AniSkip"), seg(.recap, 209, 310, "AniSkip")], length: 1400)
        let recap = out.first { $0.kind == .recap }
        XCTAssertEqual(recap?.from ?? 0, 206, accuracy: 0.5)
        XCTAssertEqual(recap?.to ?? 0, 307, accuracy: 0.5)
        XCTAssertEqual(out.filter { $0.kind == .opening }.count, 1)
    }

    /// 700: the opening heard runs into the recap; the ending matches
    /// AniSkip's, so its recap cuts the opening where the recap begins.
    func testEndingVouchesForTheRecap() {
        let out = run([seg(.opening, 0, 197), seg(.ending, 1401, 1435)],
                      [seg(.opening, 15, 165, "Anime-Skip"), seg(.recap, 165, 430, "AniSkip"), seg(.ending, 1402, 1435, "AniSkip")],
                      length: 1435)
        XCTAssertEqual(out.first { $0.kind == .opening }?.to ?? 0, 164, accuracy: 0.5)
        XCTAssertEqual(out.first { $0.kind == .recap }?.to ?? 0, 429, accuracy: 0.5)
        XCTAssertEqual(out.filter { $0.kind == .ending }.count, 1)
    }

    /// 1100: the song before the preview, from the base whose opening matches.
    func testSongBeforeThePreview() {
        let out = run([seg(.opening, 0, 99), seg(.ending, 1396, 1425)],
                      [seg(.opening, 10, 100, "Anime-Skip"), seg(.ending, 1215, 1306, "Anime-Skip")], length: 1425)
        let endings = out.filter { $0.kind == .ending }.sorted { $0.from < $1.from }
        XCTAssertEqual(endings.count, 2)
        XCTAssertEqual(endings.first?.from ?? 0, 1214, accuracy: 0.5)
    }

    /// 850: AniSkip has only the recap; it begins right after the opening heard.
    func testRecapRightAfterTheOpening() {
        let out = run([seg(.opening, 0, 165), seg(.ending, 1401, 1435)],
                      [seg(.opening, 15, 165, "Anime-Skip"), seg(.recap, 167, 276, "AniSkip")], length: 1435)
        let recap = out.first { $0.kind == .recap }
        XCTAssertEqual(recap?.from ?? 0, 165, accuracy: 0.5)
        XCTAssertEqual(recap?.to ?? 0, 274, accuracy: 0.5)
    }

    /// A base cut differently (opening 20 s off, no ending to match) is left out.
    func testOtherCutIsLeftOut() {
        let out = run([seg(.opening, 0, 197)],
                      [seg(.opening, 15, 165, "Anime-Skip"), seg(.recap, 165, 430, "Anime-Skip")], length: 1435)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.to, 197)
    }

    /// Checked marks count as this dub's own on the «Пропуски» card.
    @MainActor func testCheckedAreOurs() {
        let out = PlayerModel.verified([seg(.opening, 14, 161, "AniSkip")], by: [seg(.opening, 0, 158)], length: 1400)
        XCTAssertEqual(out.first?.isHint, false)
        XCTAssertEqual(SkipInfo.origin(out[0], dub: nil).whose, "Ваша озвучка")
    }
}
