import XCTest
@testable import AnimeLib

/// Full sync: settings, dubs and found skips between devices. For each one
/// the latest change wins.
@MainActor
final class SyncItemsTests: XCTestCase {
    /// A device: what it keeps, and what it tells the others.
    @MainActor
    private final class Device {
        var kept: [String: String]
        private(set) var items: SyncItems!
        var writes = 0

        init(_ kept: [String: String] = [:], usedAt: Double = 0) {
            self.kept = kept
            items = SyncItems(file: nil, read: { [unowned self] kind in
                self.kept.filter { k, _ in kind.prefixes.contains(where: k.hasPrefix) }
            }, write: { [unowned self] new in
                self.writes += 1
                for (k, v) in new { self.kept[k] = v }
            }, seed: { _ in usedAt / 1_000_000 })
            items.note()  // the first start: what is there has no times yet
        }

        func set(_ key: String, _ v: String?, at: Double) {
            kept[key] = v
            items.changed(SyncItems.Kind.allCases.first { $0.prefixes.contains(where: key.hasPrefix) }!)
            items.note(at: at)
        }

        @discardableResult
        func take(_ others: Device...) -> [String] {
            // As it goes through the file.
            return items.take(others.map { d in
                let file = ProgressFile(device: "B", titles: [], items: d.items.ledger)
                return try! ProgressFile.decode(ProgressFile.encode(file)).items!
            })
        }
    }

    private let now = Date().timeIntervalSince1970

    func testEveryKindGoesOver() {
        let a = Device(), b = Device()
        let all = ["pref:quality": "1080", "pref:autoNext": "false", "star": #"{"id":7}"#, "recent": #"[{"id":7}]"#,
                   "team:naruto": #"{"player":"Kodik","teamId":7}"#, "skip:1-7-2": "[]", "mal:naruto": "20", "end:1-7": "1286"]
        for (k, v) in all { a.set(k, v, at: now) }
        XCTAssertEqual(b.take(a), all.keys.sorted())
        XCTAssertEqual(b.kept, all)
    }

    func testLaterChangeWinsWhicheverWayItIsRead() {
        let a = Device(), b = Device()
        a.set("pref:quality", "720", at: now); b.set("pref:quality", "1080", at: now + 5)
        a.take(b); b.take(a)
        XCTAssertEqual(a.kept["pref:quality"], "1080")
        XCTAssertEqual(b.kept["pref:quality"], "1080")
    }

    func testEachItemIsMergedOnItsOwn() {
        let a = Device(), b = Device()
        a.set("pref:quality", "720", at: now + 9); b.set("pref:quality", "1080", at: now)
        a.set("team:x", "1", at: now); b.set("team:x", "2", at: now + 9)
        a.take(b); b.take(a)
        for d in [a, b] { XCTAssertEqual(d.kept, ["pref:quality": "720", "team:x": "2"]) }
    }

    /// What came from another device is not sent back as a change of its own.
    func testNoEcho() {
        let a = Device(), b = Device()
        a.set("pref:pip", "false", at: now)
        b.take(a)
        let sent = b.items.revision
        b.items.changed(.settings)
        XCTAssertFalse(b.items.note())
        XCTAssertEqual(b.items.revision, sent)
        XCTAssertTrue(a.take(b).isEmpty)
        XCTAssertEqual(a.writes, 0)
    }

    func testStarTakenOffIsTakenOffEverywhere() {
        let a = Device(), b = Device()
        a.set("star", #"{"id":7}"#, at: now)
        b.take(a)
        a.set("star", nil, at: now + 5)
        XCTAssertEqual(b.take(a), ["star"])
        XCTAssertNil(b.kept["star"])
        // The older star of a third device does not bring it back.
        let c = Device()
        c.set("star", #"{"id":9}"#, at: now + 1)
        b.take(c)
        XCTAssertNil(b.kept["star"])
    }

    func testFoundSkipsAreOnlyAdded() {
        let a = Device(), b = Device()
        a.set("skip:1", "[]", at: now)
        b.take(a)
        a.set("skip:1", nil, at: now + 5)
        XCTAssertTrue(b.take(a).isEmpty)
        XCTAssertEqual(b.kept["skip:1"], "[]")
    }

    /// The first start of 2.50: the device used last decides, gaps are
    /// filled, and any change made since is stronger.
    func testUndatedDataOfBothDevicesMeets() {
        let old = Device(["pref:quality": "480", "team:a": "1"], usedAt: now - 9999)
        let recent = Device(["pref:quality": "1080", "team:b": "2"], usedAt: now)
        old.take(recent); recent.take(old)
        let both = ["pref:quality": "1080", "team:a": "1", "team:b": "2"]
        XCTAssertEqual(old.kept, both)
        XCTAssertEqual(recent.kept, both)
        old.set("pref:quality", "720", at: now - 100_000)
        recent.take(old)
        XCTAssertEqual(recent.kept["pref:quality"], "720")
    }

    /// A new phone has nothing: it takes all and wipes nothing.
    func testEmptyDeviceWipesNothing() {
        let full = Device(["pref:quality": "1080", "star": "7", "skip:1": "[]"], usedAt: now), new = Device()
        XCTAssertTrue(full.take(new).isEmpty)
        new.take(full)
        XCTAssertEqual(new.kept, full.kept)
    }

    func testClockThatIsBehindStillWinsWithALaterChange() {
        let a = Device(), b = Device()
        a.set("pref:quality", "720", at: now + 3600)
        b.take(a)
        b.set("pref:quality", "1080", at: now)
        a.take(b)
        XCTAssertEqual(a.kept["pref:quality"], "1080")
    }

    func testUnknownThingsOfANewerVersionAreLeft() {
        let a = Device()
        XCTAssertTrue(a.items.take([["pref:fromTheFuture": SyncItem(v: "1", at: now), "other": SyncItem(v: "1", at: now)]]).isEmpty)
        XCTAssertTrue(a.kept.isEmpty)
    }

    func testFilesOfOlderVersionsAreRead() throws {
        let old = try ProgressFile.decode(Data(#"{"version":1,"device":"B","titles":[]}"#.utf8))
        XCTAssertNil(old.items)
    }

    /// A change made here without a word about it is not lost to an older one.
    func testChangeNotToldOfYetIsSeenBeforeTaking() {
        let a = Device(["pref:quality": "480"]), b = Device()
        b.set("pref:quality", "720", at: now - 60)
        a.kept["pref:quality"] = "1080"
        XCTAssertTrue(a.take(b).isEmpty)
        XCTAssertEqual(a.kept["pref:quality"], "1080")
    }

    // MARK: What the app itself keeps

    /// Later than anything this app has noted.
    private func soon() -> Double {
        SyncItems.Kind.allCases.forEach(SyncItems.shared.changed)
        SyncItems.shared.note()
        return max(Date().timeIntervalSince1970, SyncItems.shared.ledger.values.map(\.at).max() ?? 0) + 60
    }

    /// Settings and dubs really are written in, and read back the same.
    func testAppTakesSettingsAndDubs() throws {
        let d = UserDefaults.standard, store = Store.shared
        let pip = d.object(forKey: Prefs.Key.pip), quality = d.object(forKey: Prefs.Key.quality)
        let star = store.favoriteTeam, starName = star.flatMap { store.teamNames[$0] }
        let slug = "test-dub-\(UUID().uuidString)"
        defer {
            d.set(pip, forKey: Prefs.Key.pip); d.set(quality, forKey: Prefs.Key.quality)
            let back = star.map { #"{"id":\#($0),"name":\#(SyncItems.json(starName ?? "") ?? "\"\"")}"# }
            store.takeDubs(["star": back, "team:" + slug: nil])
        }
        let later = soon()
        let came = ["pref:pip": SyncItem(v: "false", at: later), "pref:quality": SyncItem(v: "480", at: later),
                    "star": SyncItem(v: #"{"id":990077,"name":"Test Dub"}"#, at: later),
                    "team:" + slug: SyncItem(v: #"{"player":"Kodik","teamId":990077,"typeId":2}"#, at: later)]
        SyncItems.shared.take([came])
        XCTAssertFalse(Prefs.pip)
        XCTAssertEqual(Prefs.quality, 480)
        XCTAssertEqual(store.favoriteTeam, 990077)
        XCTAssertEqual(store.teamNames[990077], "Test Dub")
        XCTAssertEqual(store.teams[slug]?.teamId, 990077)
        for (k, v) in came { XCTAssertEqual(SyncItems.shared.ledger[k], v, k) }
        SyncItems.shared.changed(.settings); SyncItems.shared.changed(.dubs)
        XCTAssertFalse(SyncItems.shared.note(), "no echo")
    }

    func testAppTakesFoundSkips() async throws {
        let id = 990_000_000 + Int.random(in: 0..<900_000)
        let later = soon()
        SyncItems.shared.take([["skip:\(id)-5-2": SyncItem(v: #"[{"from":10,"kind":"opening","to":100}]"#, at: later),
                                "end:\(id)-5": SyncItem(v: "1286", at: later)]])
        XCTAssertEqual(SiteSync.shared.endings["\(id)-5"], 1286)
        let t = try XCTUnwrap(Translation(JSON.parse(Data(#"{"id":1,"player":"Animelib","team":{"id":5,"name":"T"},"translation_type":{"id":2}}"#.utf8))))
        var found: [SkipSegment]?
        for _ in 0..<100 where found == nil {
            found = await SkipDetector.shared.cached(episode: id, translation: t)
            await Task.yield()
        }
        XCTAssertEqual(found, [SkipSegment(kind: .opening, from: 10, to: 100)])
    }

    // MARK: The place

    func testGoogleDriveIsTheDefault() {
        XCTAssertEqual(SharedFolder.place(kept: nil, hasFolder: false, usesCloud: false), .drive)
        XCTAssertEqual(SharedFolder.place(kept: "folder", hasFolder: false, usesCloud: false), .drive)
        // What was chosen, or already in use, stays.
        XCTAssertEqual(SharedFolder.place(kept: "cloud", hasFolder: false, usesCloud: false), .cloud)
        XCTAssertEqual(SharedFolder.place(kept: nil, hasFolder: true, usesCloud: true), .folder)
        XCTAssertEqual(SharedFolder.place(kept: nil, hasFolder: false, usesCloud: true), .cloud)
    }
}
