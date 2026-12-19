import XCTest
@testable import AnimeLib

/// The account's lists: which are the site's own, and their Kiku status.
@MainActor
final class ListFoldersTests: XCTestCase {
    func testKikuStatusBySiteName() {
        XCTAssertEqual(ListFolders.kikuStatus("Смотрю"), "watching")
        XCTAssertEqual(ListFolders.kikuStatus("Пересматриваю"), "rewatching")
        XCTAssertEqual(ListFolders.kikuStatus("Просмотрено"), "completed")
        XCTAssertEqual(ListFolders.kikuStatus("В планах"), "planned")
        XCTAssertEqual(ListFolders.kikuStatus("Запланировано"), "planned")
        XCTAssertEqual(ListFolders.kikuStatus("Анонсы"), "planned")
        XCTAssertEqual(ListFolders.kikuStatus("Отложено"), "paused")
        XCTAssertEqual(ListFolders.kikuStatus("Брошено"), "dropped")
    }

    func testKikuStatusIgnoresCase() {
        XCTAssertEqual(ListFolders.kikuStatus("СМОТРЮ"), "watching")
        XCTAssertEqual(ListFolders.kikuStatus("  просмотрено  "), "completed")
    }

    func testOwnListsHaveNoKikuStatus() {
        XCTAssertNil(ListFolders.kikuStatus("Любимое"))
        XCTAssertNil(ListFolders.kikuStatus(""))
        XCTAssertNil(ListFolders.kikuStatus("Watching"))
    }

    func testBuiltInLists() {
        for id in [0, 1, 2, 3, 4, 5, 21, 22, 26, 27] {
            XCTAssertTrue(ListFolders.isBuiltIn(BookmarkFolder(id: id, name: "", count: nil)), "\(id)")
        }
        for id in [-1, 6, 20, 28, 100, 12345] {
            XCTAssertFalse(ListFolders.isBuiltIn(BookmarkFolder(id: id, name: "", count: nil)), "\(id)")
        }
    }

    func testAllSumsTheCounts() {
        let lists = [BookmarkFolder(id: 1, name: "a", count: 3), BookmarkFolder(id: 2, name: "b", count: nil),
                     BookmarkFolder(id: 30, name: "c", count: 4)]
        let all = ListFolders.all(lists)
        XCTAssertEqual(all.id, BookmarkFolder.allId)
        XCTAssertEqual(all.count, 7)
        XCTAssertNil(ListFolders.all([BookmarkFolder(id: 1, name: "a", count: nil)]).count)
    }
}
