import XCTest
@testable import AnimeLib

/// «Эндинг до конца серии»: the ending is skipped to the very end of the
/// video, nothing of the episode is left after it (2.60.2). AnimeLib's
/// player and Kodik's alike.
@MainActor
final class EndingToEndTests: XCTestCase {
    private let length = 1436.0
    private let marks = [SkipSegment(kind: .opening, from: 0, to: 90),
                         SkipSegment(kind: .ending, from: 1281, to: 1371),
                         SkipSegment(kind: .outro, from: 1420, to: 1426)]
    private var kept: Any?
    private var keptSkip: Any?
    private var anime: Anime!

    override func setUp() {
        kept = UserDefaults.standard.object(forKey: Prefs.Key.endingToEnd)
        keptSkip = UserDefaults.standard.object(forKey: Prefs.Key.skipEnding)
        // Only the button: no jump of its own.
        UserDefaults.standard.set(false, forKey: Prefs.Key.skipEnding)
        anime = Anime(slug: "test-ending-end-\(UUID().uuidString)", title: "T", cover: nil)
    }

    override func tearDown() {
        UserDefaults.standard.set(kept, forKey: Prefs.Key.endingToEnd)
        UserDefaults.standard.set(keptSkip, forKey: Prefs.Key.skipEnding)
        Store.shared.removeHistory(anime.slug)
    }

    func testEndingRunsToTheEnd() {
        let list = PlayerModel.toTheEnd(marks, length: length, on: true)
        XCTAssertEqual(list, [SkipSegment(kind: .opening, from: 0, to: 90), SkipSegment(kind: .ending, from: 1281, to: length)],
                       "the dub's splash after it goes into it")
    }

    func testOffLeavesTheMarks() {
        XCTAssertEqual(PlayerModel.toTheEnd(marks, length: length, on: false), marks)
    }

    /// No ending, or the length not known yet: nothing changes.
    func testNothingToStretch() {
        let noEnding = [SkipSegment(kind: .opening, from: 0, to: 90)]
        XCTAssertEqual(PlayerModel.toTheEnd(noEnding, length: length, on: true), noEnding)
        XCTAssertEqual(PlayerModel.toTheEnd(marks, length: 0, on: true), marks)
    }

    func testAnimeLibTailIsSkipped() throws {
        try tailIsSkipped(#"{"id":1,"player":"Animelib","team":{"id":7,"name":"T"},"video":{"quality":[{"href":"/x.mp4","quality":720}]}}"#)
    }

    func testKodikTailIsSkipped() throws {
        try tailIsSkipped(#"{"id":1,"player":"Kodik","src":"//kodik.invalid/x","team":{"id":7,"name":"T"}}"#)
    }

    /// After the ending, before the end of the video: the skip button is
    /// there with the switch on, and takes the viewer to the very end.
    private func tailIsSkipped(_ dub: String) throws {
        let episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(970_000_000 + Int.random(in: 0..<9_000_000)),"number":"1","item_number":1}"#.utf8)), index: 0))
        let m = PlayerModel(anime: anime, episodes: [episode], episode: episode)
        m.mode = .native
        m.manualWatched = true
        m.current = try Translation(JSON.parse(Data(dub.utf8)))
        m.skips = marks
        m.spotForTests = (1400, length)

        UserDefaults.standard.set(false, forKey: Prefs.Key.endingToEnd)
        m.tick(1400)
        XCTAssertNil(m.activeSkip, "switched off: the tail after the ending plays")

        UserDefaults.standard.set(true, forKey: Prefs.Key.endingToEnd)
        m.tick(1400)
        XCTAssertEqual(m.activeSkip, SkipSegment(kind: .ending, from: 1281, to: length))
        XCTAssertEqual(m.playSkips.last?.to, length, "the line shows it to the end")
        XCTAssertEqual(m.skips, marks, "the marks themselves stay as found")
    }
}
