import AVFoundation
import XCTest
@testable import AnimeLib

/// The old video may fail while the player already waits to go round the
/// servers again: that changes nothing, the next round is on its way.
@MainActor
final class LateFailureTests: XCTestCase {
    func testFailureAfterTheLastServerIsLeftAlone() async throws {
        let dead = URL(fileURLWithPath: "/nowhere/old.mp4")
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":1,"number":"1","item_number":1}"#.utf8)), index: 0))
        let m = PlayerModel(anime: Anime(slug: "test", title: "Тест", cover: nil), episodes: [e], episode: e)
        m.autoplay = false
        let item = AVPlayerItem(url: dead)
        m.player.replaceCurrentItem(with: item)
        for _ in 0..<500 where item.status == .unknown { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(item.status, .failed)
        m.candidates = [URL(string: "http://127.0.0.1:9/a.mp4")!]
        m.race = ServerRace(m.candidates)
        m.candidateIndex = m.candidates.count
        m.statusChanged(item)
        XCTAssertEqual(m.candidateIndex, 1)
        m.player.replaceCurrentItem(with: nil)
    }
}
