import XCTest
@testable import AnimeLib

/// The «просмотрено» marks: taken off on the site too, the same on every
/// device, and an episode left in its ending counted as watched.
/// Requests go into `sent` instead of the site.
@MainActor
final class WatchedMarkTests: XCTestCase {
    private var sent: [(episode: Int, seconds: Double)] = []
    private var keep: ((SiteSync.Pending) async throws -> Void)!
    private var keepSmart: Any?
    private var anime: Anime!
    private var episodes: [Episode] = []
    private let length = 1430.0
    private var site: SiteSync { .shared }
    private var store: Store { .shared }

    override func setUp() async throws {
        keepSmart = UserDefaults.standard.object(forKey: SmartCache.Key.enabled)
        // Nothing is cached ahead for the made-up episodes.
        UserDefaults.standard.set(false, forKey: SmartCache.Key.enabled)
        keep = site.save
        site.enabledInTests = true
        site.save = { [weak self] p in self?.sent.append((p.episode!.id, p.seconds)) }
        anime = Anime(slug: "test-marks-\(UUID().uuidString)", title: "T", cover: nil)
        // New ids every time: the marks stay in the app's store.
        let base = 900_000_000 + Int.random(in: 0..<9_000_000) * 10
        episodes = try (1...6).map { n in
            try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(base + n),"number":"\#(n)","item_number":\#(n)}"#.utf8)), index: n - 1))
        }
    }

    override func tearDown() async throws {
        await site.sent(anime.slug)
        site.save = keep
        site.enabledInTests = nil
        UserDefaults.standard.set(keepSmart, forKey: SmartCache.Key.enabled)
        store.unmark(episodes.map(\.id))
        store.removeHistory(anime.slug)
    }

    private func player(_ i: Int, at: Double, ending: Double? = nil, length: Double? = nil) -> PlayerModel {
        let m = PlayerModel(anime: anime, episodes: episodes, episode: episodes[i])
        m.mode = .native
        m.spotForTests = (at, length ?? self.length)
        m.kodikEnding = ending
        m.current = try? Translation(JSON.parse(Data(#"{"id":1,"player":"Kodik","src":"//kodik.invalid/x","team":{"id":7,"name":"T"}}"#.utf8)))
        return m
    }

    /// As time passes while it plays.
    private func play(_ m: PlayerModel, at: Double) async {
        m.lastRecord = .distantPast
        m.watch(at)
        await site.sent(anime.slug)
    }

    private func isWatched(_ i: Int) -> Bool { site.isWatched(episodes[i], slug: anime.slug, episodes: episodes) }

    // MARK: 1. The mark taken off reaches the site

    /// The ending still plays after the mark was taken off: the next second
    /// used to mark the episode again and move the site on.
    /// Watched on the site: everything before its spot, and the episode it
    /// stands on when only its ending was left, even with that episode's own
    /// length unknown (its frame not made): the episodes next to it tell.
    func testSiteSpotMarksEvenWithNoLength() {
        let d = UserDefaults.standard, key = "episodeDurations"
        let kept = d.dictionary(forKey: key)
        defer { d.set(kept, forKey: key); site.takeBookmarkForTests(anime.slug, nil) }
        var all = kept as? [String: Double] ?? [:]
        for i in [0, 1, 2, 4] { all[String(episodes[i].id)] = 1430 }
        d.set(all, forKey: key)
        XCTAssertNil(site.knownLength(episodes[3].id))

        site.takeBookmarkForTests(anime.slug, SiteBookmark(episodeId: episodes[3].id, position: 1362, status: 21, updated: Date()))
        XCTAssertTrue(isWatched(2), "before the spot")
        XCTAssertTrue(isWatched(3), "the spot is in its last minute")
        XCTAssertFalse(isWatched(4))

        // Standing at its start: not watched yet, the ones before are.
        site.takeBookmarkForTests(anime.slug, SiteBookmark(episodeId: episodes[4].id, position: 0, status: 21, updated: Date()))
        XCTAssertTrue(isWatched(3))
        XCTAssertFalse(isWatched(4))
    }

    /// The eye on the site's list leaves the spot on that episode at 0:00
    /// (the time and the player of before stay): it is watched. The app used
    /// to leave the next episode at 0:00 after marking one: that one is not.
    func testEpisodeMarkedOnTheSiteIsWatched() throws {
        func bookmark(_ id: Int, _ progress: String, at: Date = Date()) throws -> SiteBookmark {
            let iso = ISO8601DateFormatter().string(from: at)
            let json = #"{"item_id":\#(id),"status":21,"progress":"\#(progress)","updated_at":"\#(iso)","meta":{"item_number":1,"team":7,"player":"Animelib"}}"#
            return try XCTUnwrap(SiteBookmark(JSON.parse(Data(json.utf8))))
        }
        defer { site.takeBookmarkForTests(anime.slug, nil) }
        site.takeBookmarkForTests(anime.slug, try bookmark(episodes[0].id, "00:00", at: Date().addingTimeInterval(-3600)))
        XCTAssertTrue(isWatched(0), "marked on the site")
        XCTAssertFalse(isWatched(1))
        XCTAssertEqual(site.resumePoint(slug: anime.slug, episodes: episodes)?.episode.id, episodes[1].id, "goes on with the next")

        // A little way in: being watched, not done.
        site.takeBookmarkForTests(anime.slug, try bookmark(episodes[0].id, "05:28"))
        XCTAssertFalse(isWatched(0))

        // Marked here, and the site put on the next episode at 0:00 then.
        store.record(anime: anime, episode: episodes[1], position: 0, duration: length, seen: true)
        site.takeBookmarkForTests(anime.slug, try bookmark(episodes[2].id, "00:00"))
        XCTAssertTrue(isWatched(1))
        XCTAssertFalse(isWatched(2), "the app's own move on, not a mark")

        // Taken off here: the site's 0:00 doesn't put it back.
        store.record(anime: anime, episode: episodes[3], position: 0, duration: length, seen: false)
        site.takeBookmarkForTests(anime.slug, try bookmark(episodes[3].id, "00:00", at: Date().addingTimeInterval(-3600)))
        XCTAssertFalse(isWatched(3))
    }

    func testTypicalLengthOfNeighbours() {
        XCTAssertEqual(SiteSync.typicalLength(around: 2, of: [1400, 1430, nil, 1440, nil]), 1430)
        XCTAssertNil(SiteSync.typicalLength(around: 0, of: [nil, nil]))
    }

    func testUnmarkInTheEndingStays() async {
        let m = player(1, at: 600)
        await play(m, at: 1400)
        XCTAssertEqual(sent.last?.episode, episodes[2].id, "watched: the site is on the next one")
        m.toggleWatched()
        await site.sent(anime.slug)
        XCTAssertEqual(sent.last?.episode, episodes[1].id)
        XCTAssertEqual(sent.last?.seconds, SiteSync.leastSpot, "not 0:00, the site's mark")
        let n = sent.count
        await play(m, at: 1405)
        m.record(force: true)
        await site.sent(anime.slug)
        XCTAssertEqual(sent.count, n, "nothing more is sent")
        XCTAssertFalse(isWatched(1))
        XCTAssertFalse(m.isWatched)

        // Back to the middle: it is watched as any other from there.
        m.spotForTests?.at = 300
        m.record(force: true)
        await site.sent(anime.slug)
        XCTAssertEqual(sent.last?.episode, episodes[1].id)
        XCTAssertEqual(sent.last?.seconds, 300)
        await play(m, at: 1400)
        XCTAssertEqual(sent.last?.episode, episodes[2].id)
        XCTAssertTrue(isWatched(1))
    }

    func testUnmarkInTheMiddleKeepsThePlace() async {
        let m = player(2, at: 500)
        m.toggleWatched()
        await site.sent(anime.slug)
        XCTAssertEqual(sent.last?.episode, episodes[3].id)
        m.toggleWatched()
        await site.sent(anime.slug)
        XCTAssertEqual(sent.last?.episode, episodes[2].id)
        XCTAssertEqual(sent.last?.seconds, 500)
        XCTAssertFalse(isWatched(2))
    }

    /// Pressed before the video has loaded.
    func testUnmarkWithNoLengthYet() async {
        store.takeMarks(from: [file(watched: [episodes[2].id: 1])])
        XCTAssertTrue(isWatched(2))
        let m = player(2, at: 0, length: 0)
        m.toggleWatched()
        await site.sent(anime.slug)
        XCTAssertEqual(sent.last?.episode, episodes[2].id)
        XCTAssertEqual(sent.last?.seconds, SiteSync.leastSpot, "not 0:00, the site's mark")
        XCTAssertFalse(isWatched(2))
    }

    /// The site stands before this episode: it is unwatched there anyway,
    /// and going to it would mark the ones in between.
    func testUnmarkAheadOfTheSiteMovesNothing() async {
        await play(player(0, at: 1), at: 400)
        store.takeMarks(from: [file(watched: [episodes[4].id: 1])])
        let n = sent.count
        player(4, at: 100).toggleWatched()
        await site.sent(anime.slug)
        XCTAssertEqual(sent.count, n)
        XCTAssertEqual(store.marks().unwatched[episodes[4].id] != nil, true)
        XCTAssertEqual(site.bookmarks[anime.slug]?.episodeId, episodes[0].id)
    }

    /// The place saved just before is slow on its way: it still arrives first.
    func testSpotsArriveInOrder() async {
        var first = true
        site.save = { [weak self] p in
            if first { first = false; try? await Task.sleep(nanoseconds: 300_000_000) }
            self?.sent.append((p.episode!.id, p.seconds))
        }
        let m = player(1, at: 1)
        m.lastRecord = .distantPast
        m.watch(1400)
        m.toggleWatched()
        await site.sent(anime.slug)
        XCTAssertEqual(sent.map(\.episode), [episodes[2].id, episodes[1].id])
    }

    // MARK: 2. The marks on every device

    private func file(_ device: String = "B", watched: [Int: Double] = [:], unwatched: [Int: Double] = [:],
                      titles: [TitleSpot] = []) -> ProgressFile {
        ProgressFile(device: device, titles: titles, marks: EpisodeMarks(watched: watched, unwatched: unwatched))
    }

    /// The iPad has one more marked than the iPhone, from before the marks
    /// carried their times; its file goes over and nothing new is left.
    func testMarkFromTheOtherDeviceFillsIn() throws {
        for e in episodes.prefix(4) {
            store.record(anime: anime, episode: e, position: length, duration: length, seen: true)
        }
        XCTAssertEqual(episodes.filter { !site.isWatched($0, line: nil) }.count, 2)
        XCTAssertEqual(site.resumePoint(slug: anime.slug, episodes: episodes)?.episode, episodes[4])
        let ipad = file(watched: Dictionary(uniqueKeysWithValues: episodes.prefix(5).map { ($0.id, 0) }))
        let came = try ProgressFile.decode(ProgressFile.encode(ipad))
        XCTAssertEqual(store.takeMarks(from: [came]), 1)
        XCTAssertEqual(episodes.filter { !site.isWatched($0, line: nil) }.count, 1)
        XCTAssertEqual(site.resumePoint(slug: anime.slug, episodes: episodes)?.episode, episodes[5], "not the one marked there")
        XCTAssertEqual(store.takeMarks(from: [came]), 0, "the second time nothing changes")
    }

    func testLaterMarkWinsBothWays() {
        let id = episodes[0].id, now = Date().timeIntervalSince1970
        store.record(anime: anime, episode: episodes[0], position: length, duration: length, seen: true)
        XCTAssertEqual(store.takeMarks(from: [file(unwatched: [id: now - 1000])]), 0, "an older one doesn't count")
        XCTAssertTrue(isWatched(0))
        XCTAssertEqual(store.takeMarks(from: [file(unwatched: [id: now + 10])]), 1)
        XCTAssertFalse(isWatched(0))
        XCTAssertEqual(store.takeMarks(from: [file(watched: [id: 0])]), 0, "a mark with no time doesn't undo it")
        XCTAssertFalse(isWatched(0))
        XCTAssertEqual(store.takeMarks(from: [file("B", unwatched: [id: now + 10]), file("C", watched: [id: now + 20])]), 1)
        XCTAssertTrue(isWatched(0))
    }

    /// An episode behind the title's spot moves no spot, but its mark goes out.
    func testMarkBehindTheSpotIsWritten() {
        store.record(anime: anime, episode: episodes[4], position: 100, duration: length)
        let before = store.spotsRevision
        store.record(anime: anime, episode: episodes[1], position: length, duration: length, history: false, seen: true)
        XCTAssertGreaterThan(store.spotsRevision, before)
        XCTAssertNotNil(store.marks().watched[episodes[1].id])
        let marked = store.spotsRevision
        store.record(anime: anime, episode: episodes[1], position: 50, duration: length, history: false)
        XCTAssertEqual(store.spotsRevision, marked, "watched again: the mark is the same")
        XCTAssertNotNil(store.marks().watched[episodes[1].id])
        store.unmark([episodes[1].id, episodes[2].id])
        XCTAssertNotNil(store.marks().unwatched[episodes[1].id])
        XCTAssertNotNil(store.marks().unwatched[episodes[2].id], "one with no record of its own too")
    }

    func testClearedHistoryDoesNotComeBack() {
        XCTAssertFalse(SpotMerge.wins((true, 0), over: nil, at: nil, cleared: 100))
        XCTAssertFalse(SpotMerge.wins((true, 99), over: nil, at: nil, cleared: 100))
        XCTAssertTrue(SpotMerge.wins((true, 101), over: nil, at: nil, cleared: 100))
    }

    /// Files go both ways between this version and the ones before it.
    func testFilesOfOlderVersions() throws {
        let old = try ProgressFile.decode(Data(#"{"version":1,"device":"B","titles":[{"slug":"a","updated":5,"title":"","episodeId":1,"episodeLabel":"","position":1,"duration":2,"seen":true}]}"#.utf8))
        XCTAssertNil(old.marks)
        XCTAssertEqual(old.spots.first?.seen, true)
        struct Before: Decodable { var version: Int; var device: String; var titles: [TitleSpot] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        let new = try ProgressFile.encode(file(watched: [1: 2.5], titles: old.titles))
        XCTAssertEqual(try dec.decode(Before.self, from: new).titles.count, 1)
        let back = try ProgressFile.decode(new)
        XCTAssertEqual(back.marks?.watched, [1: 2.5])
        XCTAssertNil(back.spots.first?.seen, "the mark comes with its own time")
    }

    // MARK: 3. Left in the ending

    /// «Чёрный клевер 2», episode 11, as it was: Kodik, Studio Band, 21:31 of
    /// 23:50. That dub's ending starts at 21:26, the others' at 22:19.
    func testEpisodeLeftInTheEndingOfItsDub() throws {
        let page = { (m: String) in #"parseSkipButton("\#(m)", "anime");"# }
        let band = OpenSkips.parseKodikHTML(page("00-01:29,21:26-22:52"), duration: 1430).first { $0.kind == .ending }?.from
        let others = OpenSkips.parseKodikHTML(page("00-01:31,22:19-23:49"), duration: 1430).first { $0.kind == .ending }?.from
        XCTAssertEqual(band, 1286)
        XCTAssertEqual(others, 1339)
        XCTAssertFalse(WatchRule.isFinished(position: 1291, duration: 1430), "what the app said")
        XCTAssertFalse(WatchRule.isFinished(position: 1291, duration: 1430, endingStart: others), "another dub's ending is no help")
        XCTAssertTrue(WatchRule.isFinished(position: 1291, duration: 1430, endingStart: band))
        XCTAssertTrue(SiteSync.mayBeEnding(1291, of: 1430), "worth looking up")
        XCTAssertFalse(SiteSync.mayBeEnding(600, of: 1430))
        XCTAssertFalse(SiteSync.mayBeEnding(1400, of: 1430))
    }

    func testOwnDubIsAskedFirst() throws {
        func dub(_ id: Int, _ views: Int) throws -> Translation {
            try XCTUnwrap(Translation(JSON.parse(Data(
                #"{"id":\#(id),"player":"Kodik","src":"//k/\#(id)","views":\#(views),"team":{"id":\#(id),"name":"\#(id)"},"translation_type":{"id":2}}"#.utf8))))
        }
        let all = [try dub(1, 900), try dub(2, 10), try dub(3, 500)]
        XCTAssertEqual(OpenSkips.orderKodik(all, for: all[1]).first?.id, 2)
    }

    func testSkipsTakeOnlyOwnDubFromKodik() throws {
        func dub(_ id: Int, _ type: Int) throws -> Translation {
            try XCTUnwrap(Translation(JSON.parse(Data(
                #"{"id":\#(id),"player":"Kodik","src":"//k/\#(id)","views":1,"team":{"id":\#(id),"name":"\#(id)"},"translation_type":{"id":\#(type)}}"#.utf8))))
        }
        let all = [try dub(1, 1), try dub(2, 2), try dub(3, 2)]
        XCTAssertEqual(OpenSkips.ownKodik(all, for: all[1]).map(\.id), [2])
        XCTAssertTrue(OpenSkips.ownKodik(all, for: nil).isEmpty)
    }

    func testKodikEndingCountsAsWatched() async {
        let m = player(1, at: 1, ending: 1286)
        await play(m, at: 1200)
        XCTAssertFalse(isWatched(1))
        await play(m, at: 1291)
        XCTAssertEqual(store.progress[episodes[1].id]?.endingStart, 1286, "kept for the lists and the other devices")
        XCTAssertEqual(store.spots().first { $0.slug == anime.slug }?.endingStart, 1286)
        XCTAssertTrue(isWatched(1))
        XCTAssertEqual(sent.last?.episode, episodes[2].id, "the site goes on to the next one")
        XCTAssertEqual(site.resumePoint(slug: anime.slug, episodes: episodes)?.episode, episodes[2])
    }

    /// A spot saved earlier without the ending: found later, it is watched.
    func testEndingFoundLater() {
        store.record(anime: anime, episode: episodes[1], position: 1291, duration: length)
        XCTAssertEqual(site.resumePoint(slug: anime.slug, episodes: episodes)?.position, 1291)
        store.learnEnding(episodes[1].id, from: 1286)
        XCTAssertTrue(isWatched(1))
        let next = site.resumePoint(slug: anime.slug, episodes: episodes)
        XCTAssertEqual(next?.episode, episodes[2])
        XCTAssertEqual(next?.position, 0)
        // One unmarked by hand stays unmarked.
        store.record(anime: anime, episode: episodes[3], position: 1291, duration: length, seen: false)
        store.learnEnding(episodes[3].id, from: 1286)
        XCTAssertFalse(isWatched(3))
    }
}

private extension PlayerModel {
    /// The video has played on to this second, settled at its spot.
    func watch(_ at: Double) {
        spotForTests?.at = at
        settledAt = .distantPast
        tick(at)
    }
}
