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

    /// Quick presses of «10 s» add up evenly: the end of one seek between
    /// two presses must not bring the time back (2.57.11).
    func testQuickJumpsAddUp() async {
        for (press, gap) in [(6, 130), (5, 60), (4, 180)] {
            m.seek(0)
            await wait("back at the start") { !self.m.seeking }
            var shown: [Double] = []
            let start = m.position
            for n in 1...press {
                m.jump(10 * (n == press ? -1 : 1))
                let want = start + 10 * Double(n == press ? n - 2 : n)
                for _ in 0..<(gap / 10) {
                    shown.append(m.position)
                    XCTAssertEqual(m.position, want, accuracy: 0.05, "press \(n), every \(gap) ms: \(shown.map { Int($0) })")
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            await wait("the last one ended") { !self.m.seeking }
            XCTAssertEqual(m.position, start + 10 * Double(press - 2), accuracy: 0.05, "the time shown stays")
            XCTAssertEqual(m.currentTime, m.position, accuracy: 1.6, "and the video is there")
        }
    }

    /// A press while the seek of the one before is still on its way: that
    /// seek's end used to put the old time back.
    func testPressDuringTheLastSeekCounts() async {
        for n in 1...4 {
            m.jump(10)
            for _ in 0..<8 {
                XCTAssertEqual(m.position, Double(n * 10), accuracy: 0.05, "press \(n)")
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            while m.jumpTask != nil { await Task.yield() }
        }
        await wait("the last one ended") { !self.m.seeking }
        XCTAssertEqual(m.position, 40, accuracy: 0.05)
    }

    /// The same while the video plays: the time only goes on.
    func testQuickJumpsWhilePlayingNeverGoBack() async {
        m.togglePlay()
        await wait("it plays") { self.m.currentTime > 0.3 }
        var shown = [m.position]
        for _ in 1...4 {
            m.jump(10)
            for _ in 0..<14 {
                try? await Task.sleep(nanoseconds: 10_000_000)
                shown.append(m.position)
            }
        }
        await wait("the last one ended") { !self.m.seeking }
        for (a, b) in zip(shown, shown.dropFirst()) { XCTAssertGreaterThanOrEqual(b, a - 0.01, "\(shown)") }
        XCTAssertGreaterThanOrEqual(m.position, 40, "four presses are 40 s")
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
