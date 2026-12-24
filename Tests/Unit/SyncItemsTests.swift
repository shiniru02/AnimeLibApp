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
        let all = ["pref:quality": "1080", "pref:autoNext": "false", "star:naruto": #"{"id":7}"#, "recent": #"[{"id":7}]"#,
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
        a.set("star:naruto", #"{"id":7}"#, at: now)
        b.take(a)
        a.set("star:naruto", nil, at: now + 5)
        XCTAssertEqual(b.take(a), ["star:naruto"])
        XCTAssertNil(b.kept["star:naruto"])
        // The older star of a third device does not bring it back.
        let c = Device()
        c.set("star:naruto", #"{"id":9}"#, at: now + 1)
        b.take(c)
        XCTAssertNil(b.kept["star:naruto"])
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
        let full = Device(["pref:quality": "1080", "star:naruto": "7", "skip:1": "[]"], usedAt: now), new = Device()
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
        let slug = "test-dub-\(UUID().uuidString)", other = "test-dub-\(UUID().uuidString)"
        defer {
            d.set(pip, forKey: Prefs.Key.pip); d.set(quality, forKey: Prefs.Key.quality)
            store.takeDubs(["star:" + slug: nil, "team:" + slug: nil])
        }
        let later = soon()
        let came = ["pref:pip": SyncItem(v: "false", at: later), "pref:quality": SyncItem(v: "480", at: later),
                    "star:" + slug: SyncItem(v: #"{"id":990077,"name":"Test Dub"}"#, at: later),
                    "team:" + slug: SyncItem(v: #"{"player":"Kodik","teamId":990077,"typeId":2}"#, at: later)]
        SyncItems.shared.take([came])
        XCTAssertFalse(Prefs.pip)
        XCTAssertEqual(Prefs.quality, 480)
        XCTAssertEqual(store.favorite(for: slug), 990077)
        XCTAssertNil(store.favorite(for: other), "the star is this title's only")
        XCTAssertEqual(store.teamNames[990077], "Test Dub")
        XCTAssertEqual(store.teams[slug]?.teamId, 990077)
        for (k, v) in came { XCTAssertEqual(SyncItems.shared.ledger[k], v, k) }
        SyncItems.shared.changed(.settings); SyncItems.shared.changed(.dubs)
        XCTAssertFalse(SyncItems.shared.note(), "no echo")
    }

    func testAppTakesFoundSkips() async throws {
        let id = 990_000_000 + Int.random(in: 0..<900_000)
        let later = soon()
        let old = id + 1
        SyncItems.shared.take([["skip:a\(SkipDetector.algorithm):\(id)-5-2": SyncItem(v: #"[{"from":10,"kind":"opening","to":100}]"#, at: later),
                                // Found by an older search on a device not yet updated.
                                "skip:\(old)-5-2": SyncItem(v: #"[{"from":20,"kind":"opening","to":110}]"#, at: later),
                                "end:own:\(id)-5": SyncItem(v: "1286", at: later),
                                // Could be another dub's: from a device not yet updated.
                                "end:\(old)-5": SyncItem(v: "1200", at: later)]])
        XCTAssertEqual(SiteSync.shared.endings["\(id)-5"], 1286)
        XCTAssertNil(SiteSync.shared.endings["\(old)-5"])
        let t = try XCTUnwrap(Translation(JSON.parse(Data(#"{"id":1,"player":"Animelib","team":{"id":5,"name":"T"},"translation_type":{"id":2}}"#.utf8))))
        var found: [SkipSegment]?
        for _ in 0..<100 where found == nil {
            found = await SkipDetector.shared.cached(episode: id, translation: t)
            await Task.yield()
        }
        XCTAssertEqual(found, [SkipSegment(kind: .opening, from: 10, to: 100)])
        let stale = await SkipDetector.shared.cached(episode: old, translation: t)
        XCTAssertNil(stale, "an older search's result is searched again here")
    }

    /// Everything in the settings but the covers per row goes over.
    func testAppTakesListsAndTheRestOfTheSettings() {
        let d = UserDefaults.standard, search = SearchState.shared.recent
        let order = d.object(forKey: ListFolders.orderKey), hidden = d.object(forKey: ListFolders.hiddenKey)
        let delete = d.object(forKey: Prefs.Key.deleteWatchedDownloads), names = NameTranslator.shared.enabled
        let slug = "test-list-\(UUID().uuidString)"
        defer {
            SyncItems.writeLists(["order:" + slug: nil, "kiku:" + slug: nil])
            SearchState.shared.take(search)
            d.set(order, forKey: ListFolders.orderKey); d.set(hidden, forKey: ListFolders.hiddenKey)
            d.set(delete, forKey: Prefs.Key.deleteWatchedDownloads); NameTranslator.shared.enabled = names
        }
        let later = soon()
        let came = ["order:" + slug: SyncItem(v: #""newest""#, at: later), "list:order": SyncItem(v: "[3,1,2]", at: later),
                    "list:hidden": SyncItem(v: "[2,9]", at: later), "search": SyncItem(v: #"["наруто","блич"]"#, at: later),
                    "kiku:" + slug: SyncItem(v: #"{"id":7,"title":"T"}"#, at: later),
                    "pref:deleteWatchedDownloads": SyncItem(v: "true", at: later),
                    "pref:translateEpisodeNames": SyncItem(v: "true", at: later),
                    "pref:gridColumnsPortrait": SyncItem(v: "5", at: later)]
        let taken = SyncItems.shared.take([came])
        XCTAssertFalse(taken.contains("pref:gridColumnsPortrait"), "each device keeps its own grid")
        XCTAssertEqual(EpisodeOrder.stored(for: slug), "newest")
        XCTAssertEqual(ListFolders.order, [3, 1, 2])
        XCTAssertEqual(ListFolders.hidden, [2, 9])
        XCTAssertEqual(SearchState.shared.recent, ["наруто", "блич"])
        XCTAssertEqual(KikuSync.shared.mappings[slug]?.id, 7)
        XCTAssertTrue(Prefs.deleteWatchedDownloads)
        XCTAssertTrue(NameTranslator.shared.enabled)
        SyncItems.shared.changed(.settings)
        XCTAssertFalse(SyncItems.shared.note(), "no echo")
    }

    /// The update to 2.51: what 2.50 did not carry is not taken for a change
    /// made today, so the device used last decides.
    func testSettingsNewToTheSyncAreNoNews() {
        let old = Device(usedAt: now - 9999), recent = Device(usedAt: now)
        for d in [old, recent] { d.items.forgetCatchingUp() }
        old.set("order:x", "1", at: now + 50)
        recent.set("order:x", "2", at: now)
        old.take(recent)
        XCTAssertEqual(old.kept["order:x"], "2")
        // And from then on as any other.
        old.set("order:x", "3", at: now)
        recent.take(old)
        XCTAssertEqual(recent.kept["order:x"], "3")
    }

    // MARK: Going back to a saved version

    private func entry(_ slug: String, _ episode: Int, _ position: Double, at: Double) -> HistoryEntry {
        HistoryEntry(slug: slug, title: slug, cover: nil, episodeId: episode, episodeLabel: "", position: position,
                     duration: 1400, updated: Date(timeIntervalSince1970: at), device: "A")
    }

    func testRestoredSpotsWinOnOtherDevices() {
        let saved = [entry("a", 1, 100, at: now - 500), entry("same", 5, 50, at: now - 600), entry("b", 2, 10, at: now - 700)]
        let current = [entry("new", 9, 1, at: now - 10), entry("a", 3, 200, at: now - 20), entry("b", 4, 10, at: now - 30),
                       entry("same", 5, 50, at: now - 600)]
        let back = RestoreStamp.history(saved, over: current, removed: [:], at: Date(timeIntervalSince1970: now), device: "A")
        XCTAssertEqual(back.history.map(\.slug), ["a", "b", "same"])
        XCTAssertEqual(back.history.map(\.episodeId), [1, 2, 5])
        XCTAssertEqual(back.gone, ["new"])
        for e in back.history.prefix(2) {
            XCTAssertGreaterThan(e.updated, current.first { $0.slug == e.slug }!.updated)
        }
        XCTAssertEqual(back.history[2].updated, saved[1].updated)
    }

    func testRestoredMarksWinOnOtherDevices() {
        func p(_ seen: Bool?, _ at: Double?) -> EpisodeProgress {
            EpisodeProgress(position: 0, duration: 1400, seen: seen, markedAt: at)
        }
        let back = RestoreStamp.progress([1: p(true, 5), 2: p(true, 5), 4: p(nil, nil)],
                                         over: [1: p(true, 9), 2: p(false, 9), 3: p(true, 9), 4: p(true, 9)], at: now)
        XCTAssertEqual(back[1]?.markedAt, 9)
        XCTAssertEqual(back[2], p(true, now))
        for id in [3, 4] {
            XCTAssertEqual(back[id]?.mark, false)
            XCTAssertEqual(back[id]?.markedAt, now)
        }
    }

    func testListsMadeSinceTheVersionGo() {
        let back = BackupManager.back(to: ["search": "1", "order:a": "2"], from: ["order:a": "3", "order:b": "4"])
        XCTAssertEqual(back, ["search": "1", "order:a": "2", "order:b": nil])
        XCTAssertEqual(back.count, 3)
    }

    func testVersionsAreDatedByTheirNames() throws {
        let made = try XCTUnwrap(BackupManager.made("AnimeLib_auto_iPhone-0FF3B176_2026-12-20_12-45-57"))
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: made)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute], [2026, 12, 20, 12, 45])
        XCTAssertNil(BackupManager.made("мой файл"))
        let url = URL(fileURLWithPath: "/a")
        for (name, from) in [("AnimeLib_auto_iPhone-0FF3B176_2026-12-20_12-45-57", "iPhone"),
                             ("AnimeLib_auto_2026-12-16_21-17-00", "Автоматически"), ("AnimeLib_2026-12-20_15-16-00", "Вручную")] {
            XCTAssertEqual(BackupManager.Entry(url: url, name: name, date: made, size: 0).origin, from)
        }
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
