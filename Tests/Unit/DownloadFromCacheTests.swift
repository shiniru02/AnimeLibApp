import AVFoundation
import XCTest
@testable import AnimeLib

/// «Скачать» on an episode already whole in the cache: its file goes to the
/// downloads as it is, nothing is fetched again (Kodik too, 2.60).
@MainActor
final class DownloadFromCacheTests: XCTestCase {
    private let id = 990_400_000 + Int.random(in: 0..<90_000)
    private var keep: ((URL, Bool) async -> [Int: URL]?)!
    private let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

    private var m: PlayerModel?
    private var server: KodikServer?

    override func tearDown() async throws {
        m?.stop()
        server?.stop()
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

    // MARK: The episode playing now (2.60.1)

    /// Kodik's episode plays and the player saves it bit by bit, while the
    /// whole of it is in the cache already: «Скачать» takes the whole one.
    func testKodikEpisodePlayingIsTakenWholeFromTheCache() async throws {
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":78,"player":"Kodik","src":"//kodik-now.invalid/x","team":{"id":7,"name":"Тест"}}"#.utf8))))
        let video = try await playingVideo()
        keep = PlayerModel.kodikLinks
        PlayerModel.kodikLinks = { [keep, server] page, fresh in
            page.host == "kodik-now.invalid" ? [720: server!.link(fresh: fresh)] : await keep!(page, fresh)
        }
        try await downloadsWhilePlaying(dub, video)
    }

    /// AnimeLib's own player the same.
    func testAnimeLibEpisodePlayingIsTakenWholeFromTheCache() async throws {
        let video = try await playingVideo()
        let href = server!.link(fresh: false).deletingLastPathComponent().appendingPathComponent("x.mp4").absoluteString
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":78,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"\#(href)","quality":720}]}}"#.utf8))))
        try await downloadsWhilePlaying(dub, video)
    }

    /// A short video, padded to take long to come from the server.
    private func playingVideo() async throws -> Data {
        let made = try await TestVideo.make(seconds: 60)
        let pad = 40_000_000
        let video = try Data(contentsOf: made) + withUnsafeBytes(of: UInt32(pad).bigEndian) { Data($0) } + Data("free".utf8)
            + Data((0..<(pad - 8)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try FileManager.default.removeItem(at: made)
        server = try await KodikServer(.trickle, data: video, stream: TestStream())
        return video
    }

    private func downloadsWhilePlaying(_ dub: Translation, _ video: Data) async throws {
        let episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"5","item_number":5}"#.utf8)), index: 4))
        let anime = Anime(slug: "test-dl-now-\(id)", title: "Т", cover: nil)
        let m = PlayerModel(anime: anime, episodes: [episode], episode: episode)
        self.m = m
        m.adopt(AVPlayer())
        m.player.isMuted = true
        // Marked by hand: nothing is recorded or sent anywhere.
        m.manualWatched = true
        m.translations = [dub]
        await m.play(dub, at: nil)
        await wait("it plays", 15) { m.currentTime > 0.5 }
        XCTAssertTrue(StreamCache.isStream(m.player.currentItem?.asset), "the player saves it as it plays")
        XCTAssertNotNil(StreamCache.saved(episode: id, translation: 78, quality: 720), "part of it is saved by the player")
        try putWhole(video, dub, anime)

        await DownloadManager.shared.start(anime: anime, animeId: nil, episodes: [episode], episode: episode,
                                           translation: dub, quality: 720)
        await wait("downloaded from the cache", 3) { DownloadManager.shared.item(self.id)?.state == .done }
        let file = try XCTUnwrap(DownloadManager.shared.item(id)?.file)
        XCTAssertEqual(try Data(contentsOf: DownloadManager.url(file)), video, "the cache's file, whole")
    }

    /// Whole in the cache, in the quality asked for.
    private func putWhole(_ data: Data, _ dub: Translation, _ anime: Anime) throws {
        let name = "test-\(id).mp4"
        try data.write(to: SmartCache.folder().appendingPathComponent(name))
        SmartCache.shared.putForTests(.init(
            id: id, translationId: 78, quality: 720, slug: anime.slug, animeTitle: "Т", episodeNumber: "5",
            team: "Тест", file: name, size: Int64(data.count), received: Int64(data.count), complete: true,
            added: Date(), lastUsed: Date(), translation: dub))
    }

    private func downloadsFromTheCache(_ dub: Translation) async throws {
        let episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"5","item_number":5}"#.utf8)), index: 4))
        let anime = Anime(slug: "test-dl-cache-\(id)", title: "Т", cover: nil)
        try putWhole(data, dub, anime)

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
