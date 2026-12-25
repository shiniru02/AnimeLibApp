import XCTest
@testable import AnimeLib

/// Downloading ahead: a file that can't be written is never told of as whole.
@MainActor
final class FileFetchTests: XCTestCase {
    func testUnwritableFileIsNotDone() async throws {
        let server = try await FakeServer(.good, data: Data(repeating: 7, count: 100_000))
        defer { server.stop() }
        let file = URL(fileURLWithPath: "/nowhere/a.mp4")
        let f = RangeFetcher(url: URL(string: "http://127.0.0.1:\(server.port)/a.mp4")!, file: file, from: 0, headers: [:])
        if case .done = await f.run(progress: { _, _ in }) { XCTFail("nothing was written") }
    }

    func testWritableFileIsDone() async throws {
        let data = Data(repeating: 7, count: 100_000)
        let server = try await FakeServer(.good, data: data)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { server.stop(); try? FileManager.default.removeItem(at: file) }
        let f = RangeFetcher(url: URL(string: "http://127.0.0.1:\(server.port)/a.mp4")!, file: file, from: 0, headers: [:])
        guard case .done(100_000) = await f.run(progress: { _, _ in }) else { return XCTFail("not done") }
        XCTAssertEqual(try Data(contentsOf: file), data)
    }
}
