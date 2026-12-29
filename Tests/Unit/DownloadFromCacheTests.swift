import XCTest
@testable import AnimeLib

/// «Скачать» on an episode already whole in the cache: its file goes to the
/// downloads as it is, nothing is fetched again (Kodik too, 2.60).
@MainActor
final class DownloadFromCacheTests: XCTestCase {
    private let id = 990_400_000 + Int.random(in: 0..<90_000)
    private var keep: ((URL, Bool) async -> [Int: URL]?)!
    private let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    override func tearDown() async throws {
        if let keep { PlayerModel.kodikLinks = keep }
        DownloadManager.shared.delete(id)
        DownloadManager.shared.putForTests(nil, id: id)
        SmartCache.shared.dropForTests(id)
    }

    func testKodikEpisodeInTheCacheIsNotFetchedAgain() async throws {
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":78,"player":"Kodik","src":"//kodik-dl.invalid/x","team":{"id":7,"name":"Тест"}}"#.utf8))))
        // Kodik gives its link; a fetch from it never ends.
        keep = PlayerModel.kodikLinks
        PlayerModel.kodikLinks = { [keep] page, fresh in
            page.host == "kodik-dl.invalid" ? [720: URL(string: "http://127.0.0.1:9/720.mp4:hls:manifest.m3u8")!] : await keep!(page, fresh)
        }
        try await downloadsFromTheCache(dub)
    }

    /// AnimeLib's own player the same.
    func testAnimeLibEpisodeInTheCacheIsNotFetchedAgain() async throws {
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":78,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"http://127.0.0.1:9/x.mp4","quality":720}]}}"#.utf8))))
        try await downloadsFromTheCache(dub)
    }

    private func downloadsFromTheCache(_ dub: Translation) async throws {
        let episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"5","item_number":5}"#.utf8)), index: 4))
        let anime = Anime(slug: "test-dl-cache-\(id)", title: "Т", cover: nil)
        // Whole in the cache, in the quality asked for.
        let name = "test-\(id).mp4"
        try data.write(to: SmartCache.folder().appendingPathComponent(name))
        SmartCache.shared.putForTests(.init(
            id: id, translationId: 78, quality: 720, slug: anime.slug, animeTitle: "Т", episodeNumber: "5",
            team: "Тест", file: name, size: Int64(data.count), received: Int64(data.count), complete: true,
            added: Date(), lastUsed: Date(), translation: dub))

        await DownloadManager.shared.start(anime: anime, animeId: nil, episodes: [episode], episode: episode,
                                           translation: dub, quality: 720)
        await wait("downloaded from the cache", 5) { DownloadManager.shared.item(self.id)?.state == .done }
        let item = try XCTUnwrap(DownloadManager.shared.item(id))
        let file = try XCTUnwrap(item.file)
        XCTAssertEqual(try Data(contentsOf: DownloadManager.url(file)), data, "the cache's file, whole")
    }

    private func wait(_ what: String, _ seconds: Double, _ ok: () -> Bool) async {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if ok() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never happened: \(what)")
    }
}
