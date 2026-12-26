import XCTest
@testable import AnimeLib

/// One Piece 806–809 (Shachiburi), saved before 2.59.1, kept «опенинг
/// 0:00–3:46» found by the sound: the song ends at 2:45, a recap follows to
/// 4:20. Such marks are found again; AniSkip's ending then comes with them.
@MainActor
final class KeptSkipsTests: XCTestCase {
    private func seg(_ k: SkipSegment.Kind, _ a: Double, _ b: Double, _ src: String? = "звук", hint: Bool? = nil) -> SkipSegment {
        SkipSegment(kind: k, from: a, to: b, hint: hint, source: src)
    }

    /// Found without internet, by an older search, or missing a part: looked for again.
    func testWhatIsLookedForAgain() {
        let whole = [seg(.opening, 0, 165), seg(.ending, 1402, 1448)]
        let half = [seg(.opening, 0, 226)]
        let now = SkipDetector.algorithm
        XCTAssertTrue(SkipsAhead.stale(nil, by: now, full: true, at: Date()))
        XCTAssertTrue(SkipsAhead.stale(whole, by: nil, full: nil, at: nil), "kept before 2.59.1")
        XCTAssertTrue(SkipsAhead.stale(whole, by: now - 1, full: true, at: Date()), "an older search")
        XCTAssertTrue(SkipsAhead.stale(whole, by: now, full: false, at: Date()), "found without internet")
        XCTAssertFalse(SkipsAhead.stale(whole, by: now, full: true, at: Date()))
        // No end: again, but not on every return to the app.
        XCTAssertFalse(SkipsAhead.stale(half, by: now, full: true, at: Date().addingTimeInterval(-3600)))
        XCTAssertTrue(SkipsAhead.stale(half, by: now, full: true, at: Date().addingTimeInterval(-25 * 3600)))
    }

    /// What the sound gave before is dropped; the bases' own marks stay.
    func testOldSoundMarksGo() {
        let kept = SkipsAhead.withoutOldSound([seg(.opening, 0, 226), seg(.ending, 1290, 1384, "сайт"),
                                               seg(.recap, 165, 260, "звук · AniSkip"), seg(.intro, 0, 9, nil)])
        XCTAssertEqual(kept, [seg(.ending, 1290, 1384, "сайт")])
    }

    /// AniSkip's ending (808: 23:22–24:08) is taken once its opening ends
    /// where this dub's does; against the old 3:46 nothing matched and it was lost.
    func testAniSkipEndingComesWithTheRightOpening() {
        let aniskip = [seg(.opening, 0, 165, "AniSkip", hint: true), seg(.recap, 165, 260, "AniSkip", hint: true),
                       seg(.ending, 1402, 1448, "AniSkip", hint: true)]
        XCTAssertTrue(PlayerModel.verified(aniskip, by: [seg(.opening, 0, 226)], length: 1450).isEmpty)
        let ours = [seg(.opening, 0, 164)]
        let checked = PlayerModel.verified(aniskip, by: ours, length: 1450)
        XCTAssertTrue(checked.contains { $0.kind == .ending && abs($0.from - 1401) < 2 }, "\(checked)")
        let all = PlayerModel.withChecked(ours, checked)
        XCTAssertEqual(all.map(\.kind), [.opening, .recap, .ending])
    }

    /// The sound heard part of the recap: the checked base's tells where it ends.
    func testHeardRecapIsCompletedByTheBase() {
        let ours = [seg(.opening, 0, 165), seg(.recap, 165, 226)]
        let all = PlayerModel.withChecked(ours, [seg(.recap, 165, 260, "звук · AniSkip")])
        XCTAssertEqual(all.filter { $0.kind == .recap }.map { [$0.from, $0.to] }, [[165, 260]])
    }

    /// A second shared stretch right after the song is the recap, kept apart;
    /// the song alone is the tune to remember.
    func testStretchAfterTheSongIsTheRecap() {
        let pieces = SkipDetector.recapAfterOpening([seg(.opening, 0, 165, nil), seg(.opening, 165, 226, nil)])
        XCTAssertEqual(pieces.map(\.kind), [.opening, .recap])
        let segs = SkipDetector.merge(pieces + [seg(.intro, 0, 9, nil)])
        XCTAssertEqual(SkipDetector.tune(segs, pieces: pieces)?.to, 165)
        // Joined the old way, the song and what followed aren't learned.
        let glued = [seg(.opening, 0, 165, nil), seg(.opening, 150, 226, nil)]
        XCTAssertNil(SkipDetector.tune(SkipDetector.merge(glued), pieces: glued))
    }

    /// Without a connection iOS calls some requests «bad URL»: the log says «нет интернета».
    func testNoInternetInPlainWords() {
        let was = Connection.up
        defer { Connection.up = was }
        XCTAssertEqual(errorText(URLError(.notConnectedToInternet)), "нет интернета")
        Connection.up = false
        XCTAssertEqual(errorText(URLError(.badURL)), "нет интернета")
        Connection.up = true
        XCTAssertNotEqual(errorText(URLError(.badURL)), "нет интернета")
    }
}
