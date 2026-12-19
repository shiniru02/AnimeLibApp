import XCTest
@testable import AnimeLib

/// Episodes from Kodik are downloaded like AnimeLib's: the same file, not a stream.
@MainActor
final class KodikDownloadTests: XCTestCase {
    private var keep: ((URL, Bool) async -> [Int: URL]?)!
    private var links: [Int: URL]?
    private var asked: [Bool] = []

    override func setUp() async throws {
        keep = PlayerModel.kodikLinks
        links = Dictionary(uniqueKeysWithValues: [360, 480, 720].map {
            ($0, URL(string: "https://cloud.invalid/a/b:2026122006/\($0).mp4:hls:manifest.m3u8")!)
        })
        PlayerModel.kodikLinks = { [weak self, keep] page, fresh in
            guard page.host == "kodik.invalid" else { return await keep!(page, fresh) }
            self?.asked.append(fresh)
            return self?.links
        }
    }

    override func tearDown() async throws { PlayerModel.kodikLinks = keep }

    private func translation(_ id: Int, _ player: String, team: Int) throws -> Translation {
        let video = player == "Animelib" ? #","video":{"quality":[{"href":"/v/\#(id).mp4","quality":1080}]}"# : #","src":"//kodik.invalid/\#(id)""#
        return try XCTUnwrap(Translation(try JSON.parse(Data(
            #"{"id":\#(id),"player":"\#(player)","team":{"id":\#(team),"name":"T\#(team)"}\#(video)}"#.utf8))))
    }

    func testFileBehindTheStream() {
        XCTAssertEqual(KodikStream.file(URL(string: "https://c.invalid/x:1/720.mp4:hls:manifest.m3u8")!)?.absoluteString,
                       "https://c.invalid/x:1/720.mp4")
        XCTAssertEqual(KodikStream.file(URL(string: "https://c.invalid/720.mp4")!)?.absoluteString, "https://c.invalid/720.mp4")
        XCTAssertNil(KodikStream.file(URL(string: "https://c.invalid/720/index.m3u8")!))
    }

    func testPickedQualityOrTheNearestBelow() async throws {
        let t = try translation(1, "Kodik", team: 7)
        let exact = await DownloadManager.source(t, quality: 480)
        XCTAssertEqual(exact?.quality, 480)
        XCTAssertEqual(exact?.urls.map(\.lastPathComponent), ["480.mp4"])
        let best = await DownloadManager.source(t, quality: 0)
        XCTAssertEqual(best?.quality, 720)
        let above = await DownloadManager.source(t, quality: 1080)
        XCTAssertEqual(above?.quality, 720)
        _ = await DownloadManager.source(t, quality: 720, fresh: true)
        XCTAssertEqual(asked, [false, false, false, true])
    }

    func testKodikGivingNothingIsSaid() async throws {
        links = nil
        let none = await DownloadManager.source(try translation(1, "Kodik", team: 7), quality: 720)
        XCTAssertEqual(none?.urls, [])
    }

    func testDubForSeveralEpisodes() throws {
        let list = [try translation(1, "Kodik", team: 7), try translation(2, "Animelib", team: 8), try translation(3, "Animelib", team: 9),
                    try translation(4, "Kodik", team: 9)]
        XCTAssertEqual(DownloadManager.dub(list, teamId: 7, slug: "test-none")?.id, 1, "only Kodik has it")
        XCTAssertEqual(DownloadManager.dub(list, teamId: 9, slug: "test-none")?.id, 3, "AnimeLib's player first")
        XCTAssertEqual(DownloadManager.dub([list[0]], teamId: 9, slug: "test-none")?.id, 1, "nothing else there")
        XCTAssertNil(DownloadManager.dub([], teamId: 9, slug: "test-none"))
    }
}
