import XCTest
@testable import AnimeLib

/// Skips are looked for in whatever dub plays, in either player: Kodik's
/// file is heard apart from AnimeLib's file of the same dub.
final class KodikSoundSkipsTests: XCTestCase {
    private func dub(_ id: Int, team: Int, _ name: String, kodik: Bool) throws -> Translation {
        let player = kodik ? #""player":"Kodik","src":"//kodik.test/\#(id)""#
            : #""player":"Animelib","video":{"quality":[{"href":"/v/\#(id).mp4","quality":720}]}"#
        let json = #"{"id":\#(id),\#(player),"team":{"id":\#(team),"name":"\#(name)"},"translation_type":{"id":2}}"#
        return try XCTUnwrap(Translation(JSON.parse(Data(json.utf8))))
    }

    func testKodikDubHasItsOwnKey() throws {
        let lib = try dub(1, team: 7, "Animedia", kodik: false), kod = try dub(2, team: 7, "Animedia", kodik: true)
        XCTAssertTrue(lib.isNative)
        XCTAssertTrue(kod.isKodik)
        XCTAssertNotEqual(SkipDetector.teamKey(lib), SkipDetector.teamKey(kod), "different files, different marks")
        XCTAssertEqual(SkipDetector.teamKey(lib), "7-2", "AnimeLib's found marks stay where they are")
    }

    func testNeighbourIsTheSameDubInTheSamePlayer() throws {
        let kod = try dub(2, team: 7, "Animedia", kodik: true)
        let next = [try dub(10, team: 7, "Animedia", kodik: false), try dub(11, team: 8, "AniDUB", kodik: true),
                    try dub(12, team: 7, "Animedia", kodik: true)]
        XCTAssertEqual(SkipDetector.same(as: kod, in: next)?.id, 12)
        let lib = try dub(1, team: 7, "Animedia", kodik: false)
        XCTAssertEqual(SkipDetector.same(as: lib, in: next)?.id, 10)
    }
}

/// Only the playing dub's marks: the bases' marks of it are kept as they
/// are, another release's (hints) are never used, the sound fills the rest.
final class OwnDubMarksTests: XCTestCase {
    func testAnotherReleasesMarksAreDropped() {
        let own = SkipSegment(kind: .opening, from: 60, to: 150, source: "Kodik · Animedia")
        let aniSkip = SkipSegment(kind: .ending, from: 1300, to: 1390, hint: true, source: "AniSkip")
        XCTAssertEqual(PlayerModel.ownMarks([own, aniSkip]), [own])
    }

    func testOwnMarksWinTheSoundFillsTheRest() {
        let own = SkipSegment(kind: .opening, from: 60, to: 150, source: "сайт")
        let heard = [SkipSegment(kind: .opening, from: 58, to: 149, source: "звук"),
                     SkipSegment(kind: .ending, from: 1310, to: 1400, source: "звук"),
                     SkipSegment(kind: .ending, from: 1300, to: 1390, hint: true, source: "AniSkip")]
        let out = PlayerModel.ownFirst([own], heard)
        XCTAssertEqual(out.filter { $0.kind == .opening }.map(\.from), [60], "the base of this dub, as it is")
        XCTAssertEqual(out.filter { $0.kind == .ending }.map(\.from), [1310], "the sound for the ending")
        XCTAssertFalse(out.contains(where: \.isHint))
    }

    func testLibriaIsItsOwnRelease() throws {
        let json = #"{"id":5,"player":"Animelib","team":{"id":3,"name":"AniLiberty (AniLibria)"},"translation_type":{"id":2},"video":{"quality":[{"href":"/v.mp4","quality":720}]}}"#
        let t = try XCTUnwrap(Translation(JSON.parse(Data(json.utf8))))
        XCTAssertTrue(OpenSkips.isLibria(t))
    }
}
