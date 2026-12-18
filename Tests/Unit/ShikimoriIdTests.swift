import XCTest
@testable import AnimeLib

/// The title's Shikimori (= MyAnimeList) id from the link the site gives.
final class ShikimoriIdTests: XCTestCase {
    func testFromLinks() {
        XCTAssertEqual(AnimeDetails.extractShikimoriId("https://shikimori.one/animes/52991-sousou-no-frieren"), "52991")
        XCTAssertEqual(AnimeDetails.extractShikimoriId("https://shikimori.one/animes/z12345-name"), "12345")
        XCTAssertEqual(AnimeDetails.extractShikimoriId("https://shikimori.one/animes/52991"), "52991")
        XCTAssertEqual(AnimeDetails.extractShikimoriId("/animes/x777"), "777")
    }

    func testDigitsInTheHostDoNotCount() {
        XCTAssertEqual(AnimeDetails.extractShikimoriId("https://shikimori1.one/animes/123-name"), "123")
    }

    func testOtherShapes() {
        // No /animes/ part: the first number in the link.
        XCTAssertEqual(AnimeDetails.extractShikimoriId("https://example.org/title/4567"), "4567")
        XCTAssertEqual(AnimeDetails.extractShikimoriId("4567"), "4567")
    }

    func testNothing() {
        XCTAssertNil(AnimeDetails.extractShikimoriId(nil))
        XCTAssertNil(AnimeDetails.extractShikimoriId(""))
        XCTAssertNil(AnimeDetails.extractShikimoriId("https://shikimori.one/animes/"))
    }

    func testDetailsReadIt() throws {
        let text = #"{"slug_url":"1--t","shikimori_href":"https://shikimori.one/animes/z42-t"}"#
        let d = try XCTUnwrap(AnimeDetails(try JSON.parse(Data(text.utf8))))
        XCTAssertEqual(d.shikimoriId, "42")
    }
}
