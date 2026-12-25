import XCTest
@testable import AnimeLib

/// The feed asked the site about fifty things at every launch (2.58.6): what
/// one list says is not asked title by title, and what hardly changes stays
/// on the phone. An old answer is never given out as a new one.
@MainActor
final class SiteRequestsTests: XCTestCase {
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [URLRequest] = []
        var requests: [URLRequest] { lock.withLock { list } }
        func note(_ r: URLRequest) -> Int { lock.withLock { list.append(r); return list.count } }
    }
    private let site = Site()
    private var slug = ""

    override func setUp() { slug = "test-\(UUID().uuidString.lowercased())" }
    override func tearDown() {
        API.answerInTests = nil
        SiteSync.shared.takeBookmarkForTests(slug, nil)
    }

    /// Answers what is about the test's title; the app's own requests get nothing.
    private func answer(_ how: @escaping @Sendable (Int, URLRequest) throws -> String) {
        let site = site, slug = slug
        API.answerInTests = { r in
            let body = r.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
            guard r.url!.absoluteString.contains(slug) || body.contains(slug) else { return (Data("{}".utf8), 404) }
            return (Data(try how(site.note(r), r).utf8), 200)
        }
    }

    private let episodes = #"{"data":[{"id":1,"number":"1","item_number":1},{"id":2,"number":"2","item_number":2}]}"#

    private func listed(uploaded: Int, item: Int = 1, progress: String = "12:40") throws -> [JSON] {
        [try JSON.parse(Data(#"{"id":5,"item_id":\#(item),"progress":"\#(progress)","status":21,"updated_at":"2026-12-01T10:00:00.000000Z","meta":{"team":7,"player":"Kodik"},"media":{"slug_url":"\#(slug)","last_item_at":"x","items_count":{"uploaded":\#(uploaded),"total":26}}}"#.utf8))]
    }

    // MARK: No answer

    func testSilentSiteIsAskedOnceMore() async throws {
        let e = episodes
        answer { n, _ in
            if n == 1 { throw URLError(.timedOut) }
            return e
        }
        let list = try await API.shared.episodes(slug)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(site.requests.count, 2)
        XCTAssertLessThanOrEqual(site.requests[0].timeoutInterval, 8)
    }

    func testOldAnswerIsNotGivenAsNew() async throws {
        let e = episodes
        answer { n, _ in
            if n > 1 { throw URLError(.timedOut) }
            return e
        }
        _ = try await API.shared.episodes(slug)
        do {
            _ = try await API.shared.episodes(slug)
            XCTFail("the site said nothing, and the page must know")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(site.requests.count, 3, "once more, not on and on")
        // To show meanwhile, it is there; asking for it sends nothing.
        let kept = await API.kept { try await API.shared.episodes(self.slug) }
        XCTAssertEqual(kept?.count, 2)
        XCTAssertEqual(site.requests.count, 3)
    }

    func testChangeIsSentOnce() async throws {
        answer { _, _ in throw URLError(.timedOut) }
        _ = try? await API.shared.call("/bookmarks", method: "POST", body: ["media_slug": slug])
        XCTAssertEqual(site.requests.count, 1)
    }

    func testSearchesAreNotKept() {
        XCTAssertTrue(KeptAnswers.keeps("/anime", [("page", "1")]))
        XCTAssertTrue(KeptAnswers.keeps("/anime/some-title", []))
        XCTAssertTrue(KeptAnswers.keeps("/bookmarks/folder/1", []))
        XCTAssertFalse(KeptAnswers.keeps("/anime", [("page", "1"), ("q", "x")]))
        XCTAssertFalse(KeptAnswers.keeps("/anime", [("page", "2")]))
        XCTAssertFalse(KeptAnswers.keeps("/anime/some-title/bookmark", []))
        XCTAssertFalse(KeptAnswers.keeps("/episodes/12", []))
        XCTAssertFalse(KeptAnswers.keeps("/auth/me", []))
    }

    // MARK: One list instead of many questions

    func testListBringsTheSpots() throws {
        SiteSync.shared.take(try listed(uploaded: 2), askedAt: Date())
        let b = SiteSync.shared.bookmarks[slug]
        XCTAssertEqual(b?.episodeId, 1)
        XCTAssertEqual(b?.position, 760)
        XCTAssertEqual(b?.team, 7)
        XCTAssertEqual(SiteSync.shared.listed[slug]?.total, 26)
    }

    /// Watched on here while the list was on its way: that spot stays.
    func testListDoesNotUndoANewerSpot() throws {
        let asked = Date().addingTimeInterval(-3)
        SiteSync.shared.takeBookmarkForTests(slug, SiteBookmark(episodeId: 2, position: 300, status: 21, updated: Date()))
        SiteSync.shared.take(try listed(uploaded: 2), askedAt: asked)
        XCTAssertEqual(SiteSync.shared.bookmarks[slug]?.episodeId, 2)
    }

    func testEpisodesAreAskedOnlyAfterANewOne() async throws {
        let e = episodes
        answer { _, _ in e }
        SiteSync.shared.take(try listed(uploaded: 2), askedAt: Date())
        for _ in 0..<3 {
            let list = try await API.shared.episodesUnlessChanged(slug)
            XCTAssertEqual(list.count, 2)
        }
        XCTAssertEqual(site.requests.count, 1)
        SiteSync.shared.take(try listed(uploaded: 3), askedAt: Date())
        _ = try await API.shared.episodesUnlessChanged(slug)
        XCTAssertEqual(site.requests.count, 2)
    }

    // MARK: Kept on the phone

    func testNamesAreAskedOnce() async throws {
        answer { _, _ in #"{"data":{"otherNames":["A","B"],"shikimori_href":"https://shikimori.one/animes/42"}}"# }
        for _ in 0..<3 {
            let m = await API.shared.kikuTitleMeta(slug)
            XCTAssertEqual(m?.otherNames, ["A", "B"])
            XCTAssertEqual(m?.shikimoriId, "42")
        }
        XCTAssertEqual(site.requests.count, 1)
    }

    func testPlannedEpisodesAreAskedOnceADay() async throws {
        let slug = slug
        answer { _, _ in #"{"data":{"slug_url":"\#(slug)","name":"T","items_count":{"uploaded":2,"total":26}}}"# }
        for _ in 0..<3 {
            let n = await API.shared.plannedEpisodes(slug)
            XCTAssertEqual(n, 26)
        }
        XCTAssertEqual(site.requests.count, 1)
    }

    func testNamesOutliveTheLaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        TitleNames(file: file).set(slug, KikuTitleMeta(otherNames: ["A"], shikimoriId: "42"))
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(nanoseconds: 20_000_000) }
        let again = TitleNames(file: file)
        XCTAssertEqual(again.get(slug)?.otherNames, ["A"])
        XCTAssertNil(again.get(slug, now: Date().addingTimeInterval(31 * 86_400)))
    }

    func testAirDayIsAskedOnceADay() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let site = site, url = URLRequest(url: URL(string: "https://kiku.test")!), at = Date().addingTimeInterval(3600)
        let ask: @Sendable () async throws -> (at: Date, number: Int?)? = { _ = site.note(url); return (at, 5) }
        // Nobody answered: not taken for «no day».
        let none = await AirDays(file: file).get(slug) { _ = site.note(url); throw URLError(.timedOut) }
        XCTAssertNil(none)
        for _ in 0..<2 {
            let d = await AirDays(file: file).get(slug, ask: ask)
            XCTAssertEqual(d?.number, 5)
        }
        XCTAssertEqual(site.requests.count, 2)
        _ = await AirDays(file: file).get(slug, anew: true, ask: ask)
        XCTAssertEqual(site.requests.count, 3, "the feed was pulled")
        let now = Date()
        XCTAssertFalse(AirDays.isDue(.init(at: now.addingTimeInterval(60), number: 5, asked: now.addingTimeInterval(-3600))))
        XCTAssertTrue(AirDays.isDue(.init(at: now.addingTimeInterval(-60), number: 5, asked: now.addingTimeInterval(-3600))), "it is out")
        XCTAssertTrue(AirDays.isDue(.init(at: nil, number: nil, asked: now.addingTimeInterval(-90_000))))
    }
}
