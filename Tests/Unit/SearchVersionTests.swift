import XCTest
@testable import AnimeLib

/// When the search by sound changes, what an older one found is looked for
/// again: on this device, from the others and from backups.
final class SearchVersionTests: XCTestCase {
    private func dub() throws -> Translation {
        let json = #"{"id":1,"player":"Animelib","video":{"quality":[{"href":"/v/1.mp4","quality":720}]},"team":{"id":7,"name":"Animedia"},"translation_type":{"id":2}}"#
        return try XCTUnwrap(Translation(JSON.parse(Data(json.utf8))))
    }

    func testResultsCarryTheSearchVersion() throws {
        let key = SkipDetector.resultKey(1157, try dub())
        XCTAssertEqual(key, "a\(SkipDetector.algorithm):1157-7-2")
        XCTAssertTrue(SkipDetector.isCurrent(key))
        XCTAssertFalse(SkipDetector.isCurrent("1157-7-2"), "found before versions: searched again")
        XCTAssertFalse(SkipDetector.isCurrent("a\(SkipDetector.algorithm - 1):1157-7-2"), "an older search's")
        XCTAssertFalse(SkipDetector.isCurrent("a\(SkipDetector.algorithm)0:1157-7-2"), "not a version that only starts alike")
    }

    func testOlderSearchIsForgottenOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Skips"), cache = root.appendingPathComponent("Cache")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for name in ["skips.json", "malids.json", "skipmeta.json", "patterns-op-tail.json", "op-tail-0.bin",
                     "melodies-op.json", "melody-op-0.bin"] {
            try Data("{}".utf8).write(to: folder.appendingPathComponent(name))
        }
        try Data([1, 2]).write(to: cache.appendingPathComponent("1157-7-2-tail.bin"))

        SkipDetector.forgetOlderSearch(in: folder, cache: cache)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: folder.path)),
                       ["skips.json", "malids.json", "algorithm.json"],
                       "pieces, tunes and counts learned by the older search are gone; the bases' MAL ids stay")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cache.path), [], "the sound is read again")

        // Learned by this version: kept from now on.
        try Data("{}".utf8).write(to: folder.appendingPathComponent("patterns-op-tail.json"))
        SkipDetector.forgetOlderSearch(in: folder, cache: cache)
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("patterns-op-tail.json").path),
                      "only once per version")
    }
}
