import XCTest
@testable import AnimeLib

/// An episode stopped at 19:43 on another device was counted as watched by the
/// ending of the subtitles' release at 20:00, its own is at 23:18 (One Piece
/// 801, 2.57.8), and «Продолжить» opened the next one.
@MainActor
final class ForeignEndingTests: XCTestCase {
    private var anime: Anime!
    private var episodes: [Episode] = []
    private var site: SiteSync { .shared }
    private var store: Store { .shared }
    private let length = 1435.0, spot = 1183.0

    override func setUp() async throws {
        URLProtocol.registerClass(KodikPages.self)
        anime = Anime(slug: "test-foreign-\(UUID().uuidString)", title: "T", cover: nil)
        let base = 910_000_000 + Int.random(in: 0..<9_000_000) * 10
        episodes = try (1...3).map { n in
            try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(base + n),"number":"\#(n)","item_number":\#(n)}"#.utf8)), index: n - 1))
        }
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(KodikPages.self)
        site.takeBookmarkForTests(anime.slug, nil)
        store.unmark(episodes.map(\.id))
        store.removeHistory(anime.slug)
    }

    private func dub(_ id: Int, _ name: String, player: String, page: String) throws -> Translation {
        try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":\#(id),"player":"\#(player)","src":"//kodik.test/\#(page)","views":1,"team":{"id":\#(id),"name":"\#(name)"},"translation_type":{"id":2}}"#.utf8))))
    }

    /// The spot comes from the other device and from the site.
    private func stop(in own: Translation, others: [Translation]) async {
        await API.shared.answerForTests(episodes[0].id, [own] + others)
        store.record(anime: anime, episode: episodes[0], position: spot, duration: length)
        site.takeBookmarkForTests(anime.slug, SiteBookmark(episodeId: episodes[0].id, position: spot, status: 21,
                                                           updated: Date(), team: own.teamId, kodik: own.isKodik))
        site.learnEnding(slug: anime.slug, episodeId: episodes[0].id)
        await site.settled(anime.slug)
        // The store takes what was found right after.
        for _ in 0..<50 { await Task.yield() }
    }

    func testAnotherDubsEndingDoesNotMarkIt() async throws {
        await stop(in: try dub(11, "Shachiburi", player: "Animelib", page: "none"),
                   others: [try dub(12, "Субтитры", player: "Kodik", page: "ending-20-00")])
        XCTAssertFalse(site.isWatched(episodes[0], slug: anime.slug, episodes: episodes))
        let point = site.resumePoint(slug: anime.slug, episodes: episodes)
        XCTAssertEqual(point?.episode, episodes[0], "goes on with the unfinished one")
        XCTAssertEqual(point?.position, spot)
    }

    /// Its own dub's ending still counts.
    func testOwnEndingMarksIt() async throws {
        await stop(in: try dub(12, "Своя", player: "Kodik", page: "ending-20-00"), others: [])
        XCTAssertTrue(site.isWatched(episodes[0], slug: anime.slug, episodes: episodes))
        XCTAssertEqual(site.resumePoint(slug: anime.slug, episodes: episodes)?.episode, episodes[1])
    }

    /// Learnt before the update: gone from an unfinished episode, a mark stays.
    func testOldEndingsAreForgotten() {
        store.record(anime: anime, episode: episodes[0], position: 1100, duration: length, endingStart: 1200)
        store.record(anime: anime, episode: episodes[1], position: 1300, duration: length, endingStart: 1200)
        store.forgetEndings(["\(episodes[0].id)-11": 1200, "\(episodes[1].id)-11": 1200])
        XCTAssertNil(store.progress[episodes[0].id]?.endingStart)
        XCTAssertEqual(store.progress[episodes[0].id]?.position, 1100)
        XCTAssertEqual(store.progress[episodes[1].id]?.watched, true)
    }

    func testCommentsSayThereIsNoInternet() {
        XCTAssertEqual(CommentsModel.text(URLError(.notConnectedToInternet)), "Нет интернета")
        XCTAssertNotEqual(CommentsModel.text(URLError(.timedOut)), "Нет интернета")
    }
}

/// Kodik's pages, without the internet.
private final class KodikPages: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "kodik.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let marks = request.url?.path == "/ending-20-00" ? "20:00-21:00" : ""
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("parseSkipButton(\"\(marks)\", \"x\")".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
