import AVFoundation
import XCTest
@testable import AnimeLib

/// A press on pause holds, whatever the player was busy with at that moment.
@MainActor
final class PauseTests: XCTestCase {
    private var video: URL!
    private var m: PlayerModel!
    private var item: AVPlayerItem!

    override func setUp() async throws {
        video = try await TestVideo.make(seconds: 60)
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":1,"number":"1","item_number":1}"#.utf8)), index: 0))
        m = PlayerModel(anime: Anime(slug: "test", title: "Тест", cover: nil), episodes: [e], episode: e)
        item = AVPlayerItem(url: video)
        m.player.replaceCurrentItem(with: item)
        m.player.isMuted = true
        // Already marked by hand: nothing is recorded or sent anywhere.
        m.manualWatched = true
        m.mode = .native
        await wait("the video is read") { self.item.status == .readyToPlay }
    }

    override func tearDown() async throws {
        m.player.replaceCurrentItem(with: nil)
        try? FileManager.default.removeItem(at: video)
    }

    private func wait(_ what: String, _ ok: () -> Bool) async {
        for _ in 0..<500 {
            if ok() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never happened: \(what)")
    }

    private func stays(_ what: String) async {
        for _ in 0..<50 {
            XCTAssertFalse(m.playsOrWaits, what)
            if m.playsOrWaits { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testPauseDuringSeekHolds() async {
        m.togglePlay()
        XCTAssertTrue(m.playsOrWaits)
        m.seek(30)
        m.togglePlay()
        await wait("the seek ended") { !self.m.seeking }
        await stays("the end of the seek must not start the video")
        m.togglePlay()
        XCTAssertTrue(m.playsOrWaits, "another press plays")
    }

    func testPauseDuringJumpHolds() async {
        m.togglePlay()
        m.jump(10)
        m.togglePlay()
        await wait("the jump ended") { !self.m.seeking }
        await stays("the end of the jump must not start the video")
    }

    func testSeekWhilePlayingPlaysOn() async {
        m.togglePlay()
        m.seek(30)
        await wait("the seek ended") { !self.m.seeking }
        await wait("the video plays on") { self.m.player.rate > 0 }
    }

    /// Another dub picked while on pause starts, as it always did.
    func testAnotherDubPickedOnPausePlays() async throws {
        let keep = PlayerModel.kodikLinks
        defer { PlayerModel.kodikLinks = keep }
        let good = video!
        PlayerModel.kodikLinks = { page, fresh in page.host == "kodik.invalid" ? [720: good] : await keep(page, fresh) }
        let t = try XCTUnwrap(Translation(try JSON.parse(Data(
            #"{"id":1,"player":"Kodik","src":"//kodik.invalid/x","team":{"id":7,"name":"Тест"}}"#.utf8))))
        m.togglePlay()
        m.togglePlay()
        XCTAssertFalse(m.playsOrWaits)
        m.translations = [t]
        await m.play(t, at: 20)
        await wait("the new dub plays") { self.m.settledAt != nil && self.m.player.rate > 0 }
    }

    /// The video ran out of data and pause was pressed: new data must not start it.
    func testPauseDuringStallHolds() async {
        m.togglePlay()
        m.stalled(item)
        XCTAssertTrue(m.playsOrWaits, "a stall alone doesn't stop the video")
        m.togglePlay()
        m.stalled(item)
        await stays("a late stall report must not start the video")
    }
}
