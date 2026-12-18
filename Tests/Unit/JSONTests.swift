import XCTest
@testable import AnimeLib

/// Reading the site's answers: loosely, without failing on a changed type.
final class JSONTests: XCTestCase {
    func testParseCatalog() throws {
        let json = try JSON.parse(TestData.data("catalog", "json"))
        let items = json["data"].array.compactMap(Anime.init)
        XCTAssertEqual(items.count, 6)
        let first = try XCTUnwrap(items.first)
        XCTAssertEqual(first.slug, "90001--test-spring-rain")
        XCTAssertEqual(first.id, 90001)
        XCTAssertEqual(first.title, "Весенний дождь (тест)")
        XCTAssertEqual(first.subtitle, "Spring Rain (test)")
        XCTAssertEqual(first.rating, "8.71")
        XCTAssertEqual(first.type, "TV сериал")
        XCTAssertNotNil(first.cover)
        XCTAssertTrue(json["links"]["next"].isNull)
    }

    func testParseEmptyAndBroken() throws {
        XCTAssertTrue(try JSON.parse(Data()).isNull)
        XCTAssertThrowsError(try JSON.parse(Data("{not json".utf8)))
        // A bare value is fine too.
        XCTAssertEqual(try JSON.parse(Data("42".utf8)).int, 42)
    }

    func testTypesReadLoosely() throws {
        let j = try JSON.parse(Data(#"{"a":"12","b":12.0,"c":" text ","d":"","e":true,"f":"true","g":1e20,"h":"7.5","i":null}"#.utf8))
        XCTAssertEqual(j["a"].int, 12)
        XCTAssertEqual(j["b"].int, 12)
        XCTAssertEqual(j["b"].string, "12")
        XCTAssertEqual(j["c"].string, "text")
        XCTAssertEqual(j["c"].rawString, " text ")
        XCTAssertNil(j["d"].string)
        XCTAssertEqual(j["e"].bool, true)
        XCTAssertEqual(j["e"].int, 1)
        XCTAssertEqual(j["f"].bool, true)
        XCTAssertNil(j["g"].int, "too big for Int: nil, not a crash")
        XCTAssertEqual(j["h"].int, 7)
        XCTAssertEqual(j["h"].double, 7.5)
        XCTAssertTrue(j["i"].isNull)
        XCTAssertTrue(j["missing"]["deeper"].isNull)
        XCTAssertEqual(j["a"]["x"].array.count, 0)
    }

    func testBooleansAreNotNumbers() throws {
        let j = try JSON.parse(Data(#"{"t":true,"one":1}"#.utf8))
        guard case .bool = j["t"] else { return XCTFail("true read as \(j["t"])") }
        guard case .number = j["one"] else { return XCTFail("1 read as \(j["one"])") }
    }

    func testDataUnwrap() throws {
        let wrapped = try JSON.parse(Data(#"{"data":{"id":5}}"#.utf8))
        XCTAssertEqual(wrapped.data["id"].int, 5)
        let bare = try JSON.parse(Data(#"{"id":6}"#.utf8))
        XCTAssertEqual(bare.data["id"].int, 6)
    }

    func testFindAnimeInCatalog() throws {
        let json = try JSON.parse(TestData.data("catalog", "json"))
        let found = JSON.findAnime(json)
        XCTAssertEqual(found.map(\.slug), json["data"].array.compactMap { $0["slug_url"].string })
    }

    func testFindAnimeSkipsRootAndRepeats() throws {
        // A collection has a cover and a slug itself; only the titles inside count.
        let text = #"""
        {"slug_url":"collection-1","cover":{"default":"x"},"blocks":[
          {"items":[{"related":{"slug_url":"a","cover":{"default":"a.jpg"}}},
                    {"related":{"slug_url":"b","cover":{"default":"b.jpg"}}}]},
          {"items":[{"related":{"slug_url":"a","cover":{"default":"a.jpg"}}},
                    {"related":{"slug_url":"no-cover"}}]}]}
        """#
        let found = JSON.findAnime(try JSON.parse(Data(text.utf8)))
        XCTAssertEqual(found.map(\.slug), ["a", "b"])
    }

    func testFindAnimeLimit() throws {
        let json = try JSON.parse(TestData.data("catalog", "json"))
        XCTAssertEqual(JSON.findAnime(json, limit: 2).count, 2)
    }
}
