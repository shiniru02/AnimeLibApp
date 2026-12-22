import XCTest
@testable import AnimeLib

/// The star in the dub list is the title's own: another title keeps its own
/// or has none.
@MainActor
final class FavoriteDubTests: XCTestCase {
    private func dub(_ id: Int, _ team: String, views: Int) throws -> Translation {
        let json = #"{"id":\#(id),"player":"Kodik","src":"//kodik.test/\#(id)","team":{"id":\#(id),"name":"\#(team)"},"translation_type":{"id":2},"views":\#(views)}"#
        return try XCTUnwrap(Translation(JSON.parse(Data(json.utf8))))
    }

    func testStarIsEachTitlesOwn() throws {
        let store = Store.shared
        let a = "test-star-a-\(UUID().uuidString)", b = "test-star-b-\(UUID().uuidString)"
        let one = try dub(990101, "Dub One", views: 1), two = try dub(990102, "Dub Two", views: 5)
        defer { store.takeDubs(["star:" + a: nil, "star:" + b: nil]) }

        store.toggleFavorite(one, slug: a)
        XCTAssertTrue(TranslationPicker.isFavorite(one, slug: a))
        XCTAssertFalse(TranslationPicker.isFavorite(one, slug: b), "no star there: no favourite")
        XCTAssertNil(Prefs.favoriteDub(for: b))
        XCTAssertEqual(TranslationPicker.sorted([two, one], slug: a).first?.teamId, 990101, "the star on top")

        store.toggleFavorite(two, slug: b)
        XCTAssertEqual(store.favorite(for: a), 990101, "the other title keeps its star")
        XCTAssertEqual(store.favorite(for: b), 990102)

        store.toggleFavorite(one, slug: a)
        XCTAssertNil(store.favorite(for: a))
        XCTAssertEqual(store.favorite(for: b), 990102)
    }

    /// The one star for every title from before 2.56 is not spread over them.
    func testOldSharedStarIsLeftOut() {
        let slug = "test-star-\(UUID().uuidString)"
        Store.shared.takeDubs(["star": #"{"id":990103,"name":"Old"}"#])
        XCTAssertNil(Store.shared.favorite(for: slug))
        XCTAssertFalse(Store.shared.dubItems().keys.contains("star"))
    }
}
