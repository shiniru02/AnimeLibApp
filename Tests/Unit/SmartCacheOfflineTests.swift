import XCTest
@testable import AnimeLib

/// Episodes cached before 2.57.8 have no dub or episode list kept with
/// them; they still open without internet.
@MainActor
final class SmartCacheOfflineTests: XCTestCase {
    private func old(_ id: Int, _ number: String) throws -> SmartCache.Entry {
        let json = #"{"id":\#(id),"translationId":77,"quality":1080,"slug":"1--a","animeTitle":"A","episodeNumber":"\#(number)","team":"AniLibria","file":"f.mp4","size":5,"received":5,"complete":true,"added":0,"lastUsed":0}"#
        return try JSONDecoder().decode(SmartCache.Entry.self, from: Data(json.utf8))
    }

    func testOldEntryGivesItsDub() throws {
        let e = try old(10, "790")
        XCTAssertNil(e.translation)
        let t = try XCTUnwrap(SmartCache.dub(of: e))
        XCTAssertTrue(t.isNative)
        XCTAssertEqual(t.id, 77)
        XCTAssertEqual(t.team, "AniLibria")
        XCTAssertEqual(t.qualities.map(\.quality), [1080])
    }

    func testOldEntriesGiveTheirEpisodesInOrder() throws {
        let list = SmartCache.episodes(of: [try old(11, "791"), try old(10, "790")])
        XCTAssertEqual(list.map(\.id), [10, 11])
        XCTAssertEqual(list.map(\.number), ["790", "791"])
    }
}
