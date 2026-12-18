import XCTest
@testable import AnimeLib

/// Which quality plays under the quality limit from the settings.
final class TranslationQualityTests: XCTestCase {
    private func translation(_ qualities: [Int]) throws -> Translation {
        let list = qualities.map { #"{"href":"/v/\#($0).mp4","quality":\#($0)}"# }.joined(separator: ",")
        let text = #"{"id":1,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[\#(list)]}}"#
        return try XCTUnwrap(Translation(try JSON.parse(Data(text.utf8))))
    }

    func testNoLimitTakesTheBest() throws {
        XCTAssertEqual(try translation([480, 1080, 720]).pick(0)?.quality, 1080)
    }

    func testBestNotAboveTheLimit() throws {
        let t = try translation([1080, 720, 480])
        XCTAssertEqual(t.pick(720)?.quality, 720)
        XCTAssertEqual(t.pick(800)?.quality, 720)
        XCTAssertEqual(t.pick(1080)?.quality, 1080)
    }

    func testLimitAboveAll() throws {
        XCTAssertEqual(try translation([1080, 720]).pick(2160)?.quality, 1080)
    }

    func testLimitBelowAllTakesTheLowest() throws {
        XCTAssertEqual(try translation([1080, 720, 480]).pick(360)?.quality, 480)
    }

    func testQualitiesSortedBestFirst() throws {
        let t = try translation([360, 1080, 720])
        XCTAssertEqual(t.qualities.map(\.quality), [1080, 720, 360])
        XCTAssertEqual(t.bestQuality, 1080)
        XCTAssertTrue(t.isNative)
    }

    func testNoQualities() throws {
        let t = try translation([])
        XCTAssertNil(t.pick(0))
        XCTAssertNil(t.pick(720))
        XCTAssertFalse(t.isNative)
        XCTAssertEqual(t.bestQuality, 0)
    }
}
