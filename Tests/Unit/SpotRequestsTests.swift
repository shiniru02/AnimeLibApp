import AVFoundation
import XCTest
@testable import AnimeLib

/// The spot goes to the site when it matters, not several times a second.
@MainActor
final class SpotRequestsTests: XCTestCase {
    private var sent: [Double] = []
    private var keep: ((SiteSync.Pending) async throws -> Void)!
    private var anime: Anime!
    private var episode: Episode!
    private var site: SiteSync { .shared }

    override func setUp() async throws {
        keep = site.save
        site.enabledInTests = true
        anime = Anime(slug: "test-spots-\(UUID().uuidString)", title: "T", cover: nil)
        let id = 960_000_000 + Int.random(in: 0..<9_000_000)
        episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1}"#.utf8)), index: 0))
    }

    override func tearDown() async throws {
        await site.sent(anime.slug)
        site.save = keep
        site.enabledInTests = nil
        site.takeBookmarkForTests(anime.slug, nil)
        Store.shared.unmark([episode.id])
        Store.shared.removeHistory(anime.slug)
    }

    /// Spots that pile up behind a slow answer: only the last one follows.
    func testOnlyTheLastWaitingSpotIsSent() async {
        site.save = { [weak self] p in
            self?.sent.append(p.seconds)
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        site.push(anime: anime, episode: episode, next: nil, position: 100, duration: 1400, translation: nil, force: true)
        try? await Task.sleep(nanoseconds: 50_000_000)
        for n in 2...6 {
            site.push(anime: anime, episode: episode, next: nil, position: Double(n) * 100, duration: 1400, translation: nil, force: true)
        }
        await site.sent(anime.slug)
        XCTAssertEqual(sent, [100, 600])
    }

    /// The player stands still for a moment in the middle of a jump.
    func testJumpIsNoPause() async throws {
        site.save = { [weak self] p in self?.sent.append(p.seconds) }
        let video = try await TestVideo.make(seconds: 300)
        defer { try? FileManager.default.removeItem(at: video) }
        let m = PlayerModel(anime: anime, episodes: [episode], episode: episode)
        m.adopt(AVPlayer(playerItem: AVPlayerItem(url: video)))
        m.player.isMuted = true
        m.mode = .native
        // Only what is saved at once counts here.
        m.lastRecord = .distantFuture
        defer { m.player.replaceCurrentItem(with: nil) }
        await wait { m.player.currentItem?.status == .readyToPlay }
        m.togglePlay()
        await wait { m.isPlaying && m.currentTime > 0.3 }
        m.lastRecord = .distantFuture
        m.seek(60)
        await wait { !m.seeking && m.currentTime > 61 }
        await site.sent(anime.slug)
        let before = sent.count
        m.seek(120)
        await wait { !m.seeking && m.currentTime > 121 }
        m.seeking = true
        m.player.pause()
        await wait { !m.isPlaying }
        await site.sent(anime.slug)
        XCTAssertEqual(sent.count, before)

        // A real pause is saved at once.
        m.seeking = false
        m.togglePlay()
        await wait { m.isPlaying }
        m.togglePlay()
        await wait { !m.isPlaying }
        await site.sent(anime.slug)
        XCTAssertEqual(sent.count, before + 1)
    }

    /// While it plays the site hears of the spot once a minute, not twice.
    func testSavedOnceAMinute() async {
        site.save = { [weak self] p in self?.sent.append(p.seconds) }
        let start = Date()
        for s in stride(from: 0.0, through: 125, by: 5) {
            site.push(anime: anime, episode: episode, next: nil, position: 100 + s, duration: 1400, translation: nil,
                      force: false, now: start.addingTimeInterval(s))
            await site.sent(anime.slug)
        }
        XCTAssertEqual(sent, [100, 160, 220])
    }

    /// After a jump the new place goes to the site soon, not a minute later;
    /// several jumps in a row go as one.
    func testJumpIsSaved() async throws {
        site.save = { [weak self] p in self?.sent.append(p.seconds) }
        let video = try await TestVideo.make(seconds: 300)
        defer { try? FileManager.default.removeItem(at: video) }
        let m = PlayerModel(anime: anime, episodes: [episode], episode: episode)
        m.adopt(AVPlayer(playerItem: AVPlayerItem(url: video)))
        m.player.isMuted = true
        m.mode = .native
        defer { m.player.replaceCurrentItem(with: nil) }
        await wait { m.player.currentItem?.status == .readyToPlay }
        site.push(anime: anime, episode: episode, next: nil, position: 10, duration: 300, translation: nil, force: false)
        m.togglePlay()
        await wait { m.isPlaying && m.currentTime > 0.3 }
        m.lastRecord = Date()
        for to in [60.0, 90, 120] {
            m.seek(to)
            await wait { !m.seeking && m.currentTime > to }
        }
        await wait { self.sent.count > 1 }
        await site.sent(anime.slug)
        XCTAssertEqual(sent.count, 2)
        XCTAssertGreaterThan(sent.last ?? 0, 119)
    }

    func testNoAnswerIsNoMissingBookmark() {
        XCTAssertFalse(API.mayLackBookmark(URLError(.timedOut)))
        XCTAssertFalse(API.mayLackBookmark(APIError(status: 429, message: "")))
        XCTAssertFalse(API.mayLackBookmark(APIError(status: 401, message: "")))
        XCTAssertTrue(API.mayLackBookmark(APIError(status: 422, message: "")))
    }

    private func wait(_ ok: () -> Bool) async {
        for _ in 0..<500 {
            if ok() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never happened")
    }
}
