import XCTest
@testable import AnimeLib

/// One mark for one part, also in episodes saved by an older version.
@MainActor
final class SingleMarkTests: XCTestCase {
    private func seg(_ k: SkipSegment.Kind, _ a: Double, _ b: Double, _ src: String?) -> SkipSegment {
        SkipSegment(kind: k, from: a, to: b, source: src)
    }

    /// «Цветы зла» 1, AniLibria.TV: the base's marks and the sound's were
    /// kept side by side.
    func testSavedDoublesShowOnce() throws {
        let t = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":77,"player":"Animelib","team":{"id":990077,"name":"Тест"},"translation_type":{"id":2},"video":{"quality":[{"href":"/x.mp4","quality":720}]}}"#.utf8))))
        let id = 990_000_011
        let doubled = [seg(.opening, 139, 231, "звук"), seg(.opening, 143, 244, "AniLibria"),
                       seg(.ending, 1285, 1399, "звук"), seg(.ending, 1318, 1439, "AniLibria")]
        SmartCache.shared.putForTests(.init(
            id: id, translationId: 77, quality: 720, slug: "test--one", animeTitle: "Тест", episodeNumber: "1", team: "Тест",
            file: "none.mp4", size: 1, received: 1, complete: true, added: Date(), lastUsed: Date(), translation: t,
            skips: doubled, skipsBy: SkipDetector.algorithm))
        defer { SmartCache.shared.remove(id) }
        XCTAssertEqual(SkipsAhead.saved(id, t), [doubled[1], doubled[3]], "the base's stay")
    }

    func testMarksOfEverySourceAreCombinedToOne() {
        let list = PlayerModel.combine([seg(.opening, 139, 231, nil), seg(.opening, 143, 244, nil), seg(.ending, 1285, 1399, "звук"),
                                        seg(.ending, 1318, 1439, "Kodik · Тест"), seg(.ending, 1319, 1430, "сайт")])
        XCTAssertEqual(list.map(\.kind), [.opening, .ending])
        XCTAssertEqual(list.last?.source, "сайт", "the site's before the others")
    }

    /// One Piece: the song and, after it, the logo before the preview.
    func testPartsApartStay() {
        XCTAssertEqual(PlayerModel.combine([seg(.ending, 1214, 1305, "звук · Anime-Skip"), seg(.ending, 1396, 1425, "звук")]).count, 2)
    }
}
