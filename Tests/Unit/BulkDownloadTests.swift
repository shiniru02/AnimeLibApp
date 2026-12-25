import XCTest
@testable import AnimeLib

/// «Скачать» for several episodes, deleted while the app is still asking
/// about them one by one: the rest don't come.
@MainActor
final class BulkDownloadTests: XCTestCase {
    private var keep: ((URL, Bool) async -> [Int: URL]?)!
    private var asked = 0
    private var onAsk: () -> Void = {}

    override func setUp() async throws {
        keep = PlayerModel.kodikLinks
        PlayerModel.kodikLinks = { [weak self, keep] page, fresh in
            guard page.host == "kodik.invalid" else { return await keep!(page, fresh) }
            self?.asked += 1
            self?.onAsk()
            return [:]
        }
    }

    override func tearDown() async throws { PlayerModel.kodikLinks = keep }

    func testDeletedTitleStopsTheRest() async throws {
        let slug = "test--bulk"
        var episodes: [Episode] = []
        for n in 1...3 {
            let id = 980_000_000 + n
            episodes.append(try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":\#(id),"number":"\#(n)","item_number":\#(n)}"#.utf8)), index: n - 1)))
            let t = try XCTUnwrap(Translation(try JSON.parse(Data(
                #"{"id":\#(id),"player":"Kodik","src":"//kodik.invalid/\#(n)","team":{"id":7,"name":"Тест"}}"#.utf8))))
            API.shared.answerForTests(id, [t])
        }
        let dm = DownloadManager.shared
        onAsk = { dm.deleteTitle(slug) }
        await dm.startMany(anime: Anime(slug: slug, title: "Тест", cover: nil), animeId: 1, episodes: episodes,
                           picks: episodes, teamId: 7, quality: 720)
        let left = episodes.filter { dm.item($0.id) != nil }.map(\.number)
        onAsk = {}
        dm.deleteTitle(slug)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(left, [])
        XCTAssertTrue(dm.planned.isDisjoint(with: episodes.map(\.id)))
    }
}
