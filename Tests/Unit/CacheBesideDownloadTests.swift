import XCTest
@testable import AnimeLib

/// A downloaded episode is shown with the downloads only: not in «В кэше»
/// as well (2.59.3; One Piece 822 was in both).
@MainActor
final class CacheBesideDownloadTests: XCTestCase {
    private let id = 990_301
    private var file: URL { DownloadManager.folder().appendingPathComponent("\(id).mp4") }

    override func tearDown() async throws {
        DownloadManager.shared.putForTests(nil, id: id)
        SmartCache.shared.dropForTests(id)
        try? FileManager.default.removeItem(at: file)
    }

    func testDownloadedEpisodeLeavesTheCacheList() throws {
        SmartCache.shared.putForTests(SmartCache.Entry(
            id: id, translationId: 77, quality: 1080, slug: "cache-beside-test", animeTitle: "Тест",
            episodeNumber: "822", team: "Тест", file: "test-\(id).mp4", size: 100, received: 100,
            complete: true, added: Date(), lastUsed: Date()))
        XCTAssertTrue(SmartCache.shared.sortedEntries.contains { $0.id == id }, "in the cache while not downloaded")

        let e = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"822","item_number":1}"#.utf8)), index: 0))
        let t = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":77,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"/x.mp4","quality":1080}]}}"#.utf8))))
        try Data("video".utf8).write(to: file)
        DownloadManager.shared.putForTests(DownloadItem(
            id: id, anime: Anime(slug: "cache-beside-test", title: "Тест", cover: nil), animeId: 1, episode: e,
            translation: t, quality: 1080, state: .done, file: "\(id).mp4", urls: [], added: Date()), id: id)

        XCTAssertFalse(SmartCache.shared.sortedEntries.contains { $0.id == id }, "with the downloads only")
        SmartCache.shared.downloaded(id)
        XCTAssertNil(SmartCache.shared.entries[id], "the cache's own copy went")
    }
}
