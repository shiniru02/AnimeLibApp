import XCTest
@testable import AnimeLib

@MainActor
final class SkipReportsTests: XCTestCase {
    private func report(_ key: String) -> SkipReports.Report {
        .init(key: key, date: Date(), build: "2.54.13 (126)", title: "Ван-Пис", slug: "one-piece", episode: "782",
              episodeId: 1, dub: "Shachiburi", kind: "Эндинг", source: "Kodik · Субтитры", whose: "Другая озвучка: Субтитры",
              from: 1200, to: 1260, watchingAt: 1210, log: ["01:18 Kodik метки (Субтитры): эндинг 20:00–21:00"])
    }

    func testSameMarkIsWrittenOnceAndKept() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("reports-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let mark = SkipSegment(kind: .ending, from: 1200, to: 1260)
        let key = SkipReports.key(slug: "one-piece", episodeId: 1, dub: "Shachiburi", mark: mark)
        let r = SkipReports(file: file)
        r.add(report(key))
        r.add(report(key))
        XCTAssertEqual(r.count, 1, "pressed twice, written once")
        XCTAssertTrue(r.contains(key))
        XCTAssertEqual(SkipReports(file: file).reports.map(\.key), [key], "kept after a restart")
        let shared = try XCTUnwrap(r.exportFile())
        XCTAssertTrue(try String(contentsOf: shared, encoding: .utf8).contains("Kodik · Субтитры"))
        r.clear()
        XCTAssertEqual(SkipReports(file: file).count, 0)
    }

    func testOnlySkipLinesGoWithTheReport() {
        let lines = ["01:00 Экран: Лента", "01:01 AniSkip: серия 782 → опенинг 0:03–1:33", "01:02 POST /api/bookmarks → 200",
                     "01:03 Пропуски по звуку, серия 782: опенинг 0:00–2:45"]
        XCTAssertEqual(SkipReports.skipLines(lines).count, 2)
    }
}
