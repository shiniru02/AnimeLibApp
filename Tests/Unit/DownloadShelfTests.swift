import XCTest
@testable import AnimeLib

/// Saved episodes are in «Скачанное», seen in Files: `Title/806 серия.mp4`.
/// Ones saved before 2.59.2 move there from the hidden folder.
@MainActor
final class DownloadShelfTests: XCTestCase {
    private let title = "Тест: полка/файлы"
    private var dir: URL { DownloadManager.shelf().appendingPathComponent(DownloadManager.folderName(title)) }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func item(_ id: Int, number: String, file: String?, sub: String? = nil) throws -> DownloadItem {
        let e = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"\#(number)","item_number":1}"#.utf8)), index: 0))
        let t = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":77,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"/x.mp4","quality":720}]}}"#.utf8))))
        var i = DownloadItem(id: id, anime: Anime(slug: "shelf-test", title: title, cover: nil), animeId: 1, episode: e,
                             translation: t, quality: 720, state: .done, file: file, urls: [], added: Date())
        i.subtitleFile = sub
        return i
    }

    func testFolderIsInDocuments() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        XCTAssertEqual(DownloadManager.shelf().deletingLastPathComponent().standardizedFileURL, docs.standardizedFileURL)
        XCTAssertEqual(DownloadManager.shelf().lastPathComponent, "Скачанное")
    }

    func testNamesFilesCanShow() {
        XCTAssertEqual(DownloadManager.folderName("Re:Zero / 2 сезон"), "Re Zero 2 сезон")
        XCTAssertEqual(DownloadManager.folderName("  ...  "), "AnimeLib")
    }

    func testOldFilesMoveToFiles() throws {
        let fm = FileManager.default
        let old = DownloadManager.folder()
        try Data("video".utf8).write(to: old.appendingPathComponent("990001.mp4"))
        try Data("WEBVTT".utf8).write(to: old.appendingPathComponent("990001.vtt"))
        var items = [990001: try item(990001, number: "806", file: "990001.mp4", sub: "990001.vtt")]

        XCTAssertEqual(DownloadManager.shelveAll(&items), 1)
        let i = try XCTUnwrap(items[990001])
        let folder = DownloadManager.folderName(title)
        XCTAssertEqual(i.file, "\(folder)/806 серия.mp4")
        XCTAssertEqual(i.subtitleFile, "\(folder)/806 серия.vtt")
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("806 серия.mp4").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("806 серия.vtt").path))
        XCTAssertFalse(fm.fileExists(atPath: old.appendingPathComponent("990001.mp4").path), "gone from the hidden folder")
        XCTAssertEqual(DownloadManager.url(i.file!), dir.appendingPathComponent("806 серия.mp4"))
        XCTAssertEqual(DownloadManager.shelveAll(&items), 0, "moved once")
    }

    func testSameNumberGetsItsId() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("other".utf8).write(to: dir.appendingPathComponent("1 серия.mp4"))
        let name = DownloadManager.place(try item(990002, number: "1", file: nil), ext: "mp4")
        XCTAssertEqual(name, "\(DownloadManager.folderName(title))/1 серия (990002).mp4")
    }
}
