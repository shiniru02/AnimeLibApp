import XCTest
@testable import AnimeLib

/// «Where I stopped» between devices: per title the latest record wins.
final class ProgressSyncTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_797_700_000.125)

    private func spot(_ slug: String, _ position: Double, _ at: TimeInterval, episode: Int = 1,
                      device: String = "A", removed: Bool? = nil) -> TitleSpot {
        TitleSpot(slug: slug, title: slug, episodeId: episode, episodeLabel: "Серия \(episode)", position: position,
                  duration: 1440, updated: t0.addingTimeInterval(at), device: device, removed: removed)
    }

    private func file(_ device: String, _ spots: TitleSpot...) -> ProgressFile {
        ProgressFile(device: device, titles: spots)
    }

    func testFresherSpotWins() {
        let won = SpotMerge.fresher(than: [spot("a", 60, 0)], in: [file("B", spot("a", 300, 10, device: "B"))])
        XCTAssertEqual(won.map(\.position), [300])
        XCTAssertEqual(won.first?.device, "B")
    }

    func testOlderSpotIsLeft() {
        XCTAssertTrue(SpotMerge.fresher(than: [spot("a", 60, 10)], in: [file("B", spot("a", 300, 0))]).isEmpty)
    }

    /// Going back to an earlier place is fresher too: time decides, not how far it is.
    func testEarlierPlaceWatchedLaterWins() {
        let won = SpotMerge.fresher(than: [spot("a", 900, 0, episode: 5)], in: [file("B", spot("a", 30, 60, episode: 2))])
        XCTAssertEqual(won.map(\.episodeId), [2])
    }

    func testOwnSpotComingBackChangesNothing() {
        let mine = spot("a", 60, 0)
        XCTAssertTrue(SpotMerge.fresher(than: [mine], in: [file("B", mine)]).isEmpty)
    }

    /// Both devices wrote at the same time, each about its own title.
    func testTitlesAreMergedOneByOne() {
        let local = [spot("a", 500, 100), spot("b", 10, 0)]
        let won = SpotMerge.fresher(than: local, in: [file("B", spot("a", 20, 0), spot("b", 700, 50), spot("c", 5, 1))])
        XCTAssertEqual(Set(won.map(\.slug)), ["b", "c"])
    }

    func testLatestOfSeveralDevicesWinsInAnyOrder() {
        let b = file("B", spot("a", 100, 10)), c = file("C", spot("a", 200, 20))
        XCTAssertEqual(SpotMerge.fresher(than: [], in: [b, c]).map(\.position), [200])
        XCTAssertEqual(SpotMerge.fresher(than: [], in: [c, b]).map(\.position), [200])
    }

    func testRemovedTitleDoesNotComeBack() {
        let gone = spot("a", 0, 50, removed: true)
        XCTAssertTrue(SpotMerge.fresher(than: [gone], in: [file("B", spot("a", 300, 10))]).isEmpty)
        // Watched again after that: it is back.
        XCTAssertEqual(SpotMerge.fresher(than: [gone], in: [file("B", spot("a", 300, 60))]).count, 1)
    }

    func testFileRoundTrip() throws {
        let f = file("B", spot("a", 300.5, 10), spot("b", 0, 20, removed: true))
        let back = try ProgressFile.decode(ProgressFile.encode(f))
        XCTAssertEqual(back.device, "B")
        XCTAssertEqual(back.titles, f.titles)
    }

    func testBrokenFileIsAnError() {
        XCTAssertThrowsError(try ProgressFile.decode(Data("{\"device\":".utf8)))
    }

    // MARK: The folder

    func testAppFolderIsMadeOnce() {
        let drive = SharedFolder.iCloudDrive
        let app = SharedFolder.appFolder(in: drive)
        XCTAssertEqual(app.lastPathComponent, "AnimeLib")
        XCTAssertEqual(SharedFolder.appFolder(in: app), app)
        XCTAssertEqual(SharedFolder.title(of: drive), "iCloud Drive / AnimeLib")
        XCTAssertEqual(SharedFolder.title(of: app), "iCloud Drive / AnimeLib")
    }

    func testFilesStillInICloud() {
        XCTAssertEqual(SharedFolder.realName(".A1.json.icloud"), "A1.json")
        XCTAssertEqual(SharedFolder.realName("A1.json"), "A1.json")
        XCTAssertNil(SharedFolder.realName(".DS_Store"))
    }

    func testWriteAndReadBack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Progress/A.json")
        try SharedFolder.write(Data("1".utf8), to: url)
        try SharedFolder.write(Data("2".utf8), to: url)
        XCTAssertEqual(try SharedFolder.read(url), Data("2".utf8))
        XCTAssertEqual(SharedFolder.jsonFiles(in: url.deletingLastPathComponent()).map(\.url.lastPathComponent), ["A.json"])
    }

    func testOnlyOwnAutomaticCopiesAreCleared() {
        let own = "AnimeLib_auto_iPhone-A1_"
        XCTAssertTrue(BackupManager.isOwnAuto("AnimeLib_auto_iPhone-A1_2026-12-19_21-00-00", prefix: own))
        XCTAssertTrue(BackupManager.isOwnAuto("AnimeLib_auto_2026-12-18_21-00-00", prefix: own))
        XCTAssertFalse(BackupManager.isOwnAuto("AnimeLib_auto_iPad-B2_2026-12-19_21-00-00", prefix: own))
        XCTAssertFalse(BackupManager.isOwnAuto("AnimeLib_2026-12-19_21-00-00", prefix: own))
    }

    /// The app's own folder in iCloud: asked for once, then remembered.
    func testCloudFolderIsFoundOnce() {
        let asked = Counter()
        let cloud = CloudFolder { asked.add(); return URL(fileURLWithPath: "/cloud/Documents") }
        XCTAssertNil(cloud.folder)
        XCTAssertFalse(cloud.isMissing, "not known yet")
        XCTAssertEqual(cloud.find()?.path, "/cloud/Documents")
        XCTAssertEqual(cloud.find(), cloud.folder)
        XCTAssertEqual(asked.count, 1)
    }

    /// Without iCloud it is asked again only after a return to the app.
    func testMissingCloudFolderIsAskedAgainOnReturn() {
        let asked = Counter()
        let cloud = CloudFolder { asked.add(); return asked.count == 1 ? nil : URL(fileURLWithPath: "/cloud") }
        XCTAssertNil(cloud.find())
        XCTAssertNil(cloud.find())
        XCTAssertTrue(cloud.isMissing)
        XCTAssertEqual(asked.count, 1)
        cloud.recheck()
        XCTAssertNotNil(cloud.find())
    }

    func testCloudFolderTitle() {
        let documents = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/iCloud~x~animelib/Documents")
        XCTAssertEqual(SharedFolder.title(of: documents), "iCloud Drive / AnimeLib")
    }
}

private final class Counter: @unchecked Sendable {
    private(set) var count = 0
    func add() { count += 1 }
}
