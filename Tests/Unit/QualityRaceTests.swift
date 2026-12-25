import AVFoundation
import XCTest
@testable import AnimeLib

/// The quality picked twice in a row: the last one plays, however late the
/// answer about the first one comes.
@MainActor
final class QualityRaceTests: XCTestCase {
    func testLastPickedQualityPlays() async throws {
        let video = try await TestVideo.make(seconds: 30)
        defer { try? FileManager.default.removeItem(at: video) }
        let data = try Data(contentsOf: video)
        let a = try await FakeServer(.slow, data: data), b = try await FakeServer(.good, data: data)
        defer { a.stop(); b.stop(); API.testServers = nil }
        let id = 990_000_000 + Int.random(in: 0..<999_999)
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1}"#.utf8)), index: 0))
        let t = try XCTUnwrap(Translation(try JSON.parse(Data(
            #"{"id":1,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"/test-\#(id)-720.mp4","quality":720},{"href":"/test-\#(id)-480.mp4","quality":480}]}}"#.utf8))))
        let m = PlayerModel(anime: Anime(slug: "test--quality", title: "Тест", cover: nil), episodes: [e], episode: e)
        m.autoplay = false
        m.translations = [t]
        ["localhost", "127.0.0.1", "::1"].forEach { VideoWarmup.shared.forget($0) }
        // The first pick waits for slow servers, the second for quick ones.
        API.testServers = ["http://localhost:\(a.port)", "http://127.0.0.1:\(a.port)"]
        let first = Task { await m.play(t, at: nil, quality: 720) }
        for _ in 0..<200 where m.race == nil { try await Task.sleep(nanoseconds: 2_000_000) }
        API.testServers = ["http://localhost:\(b.port)", "http://127.0.0.1:\(b.port)"]
        await m.play(t, at: nil, quality: 480)
        await first.value
        XCTAssertEqual(m.quality, 480)
        XCTAssertEqual(m.candidates.first?.lastPathComponent, "test-\(id)-480.mp4")
        m.player.replaceCurrentItem(with: nil)
    }
}
