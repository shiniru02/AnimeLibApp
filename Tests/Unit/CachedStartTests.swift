import AVFoundation
import XCTest
@testable import AnimeLib

/// An episode in the cache plays from the phone at once; what the site says
/// comes while it plays (2.58.4).
@MainActor
final class CachedStartTests: XCTestCase {
    private let slug = "test-cached-\(UUID().uuidString)"
    private let id = 970_000_000 + Int.random(in: 0..<9_000_000)
    private var anime: Anime!
    private var episode: Episode!
    private var m: PlayerModel!
    private var file: URL!
    private var site: SiteSync { .shared }

    override func setUp() async throws {
        let video = try await TestVideo.make(seconds: 300)
        file = SmartCache.folder().appendingPathComponent("test-\(id).mp4")
        try FileManager.default.moveItem(at: video, to: file)
        anime = Anime(slug: slug, title: "T", cover: nil)
        episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1}"#.utf8)), index: 0))
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":77,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"/x.mp4","quality":720}]}}"#.utf8))))
        SmartCache.shared.putForTests(SmartCache.Entry(
            id: id, translationId: 77, quality: 720, slug: slug, animeTitle: "T", episodeNumber: "1", team: "Тест",
            file: file.lastPathComponent, size: 5, received: 5, complete: true, added: Date(), lastUsed: Date(),
            translation: dub, skips: [], skipsBy: SkipDetector.algorithm))
        API.shared.answerForTests(id, [dub])
        m = PlayerModel(anime: anime, episodes: [episode], episode: episode)
        m.adopt(AVPlayer())
        m.player.isMuted = true
    }

    override func tearDown() async throws {
        m.stop()
        site.takeBookmarkForTests(slug, nil)
        SmartCache.shared.dropForTests(id)
        SmartCache.shared.playerNeed = nil
        Store.shared.unmark([id])
        Store.shared.removeHistory(slug)
    }

    /// The site answers after 1.5 s: watched further on another device.
    private func lateSite(_ spot: Double) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            site.takeBookmarkForTests(slug, SiteBookmark(episodeId: id, position: spot, status: nil, updated: Date()))
        }
    }

    private func start(_ site: Task<Void, Never>) async {
        Task { await m.load(episode, resume: true, waitFor: site) }
        await wait("it plays") { self.m.isPlaying && self.m.currentTime > 0.2 }
    }

    func testStartsBeforeTheSiteAnswersAndMovesToItsSpot() async {
        let began = Date()
        await start(lateSite(200))
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.4, "the site isn't waited for")
        XCTAssertNil(Store.shared.progress[id], "nothing is saved over the other device's spot")
        await wait("it goes to the spot of the other device") { self.m.currentTime > 195 }
        await wait("saved from there on") { (Store.shared.progress[self.id]?.position ?? 0) > 195 }
    }

    /// Got ready behind «Продолжить», it isn't opened yet (2.58.5: it went from
    /// the cache a day later, never watched).
    func testGettingReadyIsNotOpening() async {
        await m.start(autoplay: false)
        await wait("it is ready") { self.m.settledAt != nil }
        XCTAssertNil(SmartCache.shared.entries[id]?.playedAt)
        m.activate()
        await wait("it plays") { self.m.isPlaying }
        XCTAssertNotNil(SmartCache.shared.entries[id]?.playedAt)
    }

    /// Moved by hand before the answer: it stays where the viewer put it.
    func testOwnSeekWins() async {
        let answer = lateSite(200)
        await start(answer)
        m.seek(100)
        await answer.value
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertLessThan(m.currentTime, 110)
        XCTAssertGreaterThan(m.currentTime, 95)
    }

    /// The site's list takes the place of the one kept on the phone.
    func testListFromTheSite() throws {
        let named = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1,"name":"Имя"}"#.utf8)), index: 0))
        let next = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id + 1),"number":"2","item_number":2}"#.utf8)), index: 1))
        m.take([named, next])
        XCTAssertEqual(m.episode.name, "Имя")
        XCTAssertEqual(m.next?.id, id + 1)
        m.take([next])
        XCTAssertEqual(m.episodes.count, 2, "a list without this episode isn't taken")
    }

    /// Another dub or quality picked since: the site is asked for it.
    func testAnotherDubPicked() throws {
        XCTAssertTrue(SmartCache.shared.startsAtOnce(id))
        let other = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":78,"player":"Animelib","team":{"id":8,"name":"Другая"},"video":{"quality":[{"href":"/y.mp4","quality":720}]}}"#.utf8))))
        Store.shared.toggleFavorite(other, slug: slug)
        defer { Store.shared.toggleFavorite(other, slug: slug) }
        XCTAssertFalse(SmartCache.shared.startsAtOnce(id))
    }

    private func wait(_ what: String, _ ok: () -> Bool) async {
        let until = Date().addingTimeInterval(8)
        while Date() < until {
            if ok() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never happened: \(what)")
    }
}
