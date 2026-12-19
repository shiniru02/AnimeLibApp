import XCTest
@testable import AnimeLib

/// A download begun in front and ended by the system: two pieces, one file.
final class DownloadPartsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func file(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testLabels() {
        XCTAssertEqual(DownloadLabel("123"), DownloadLabel(id: 123), "made by an older version")
        XCTAssertEqual(DownloadLabel(DownloadLabel(id: 5, from: 900).text), DownloadLabel(id: 5, from: 900))
        XCTAssertNil(DownloadLabel(nil))
        XCTAssertNil(DownloadLabel("x@1"))
    }

    func testTheEndGoesAfterTheStart() throws {
        let start = try file("1.part", "12345"), tail = try file("tail", "678")
        XCTAssertEqual(try FileTail.append(tail, to: start, at: 5), 8)
        XCTAssertEqual(try String(contentsOf: start, encoding: .utf8), "12345678")
    }

    /// A last piece was written after the end had been asked for.
    func testBytesPastTheAskedPlaceAreNotDoubled() throws {
        let start = try file("1.part", "123456"), tail = try file("tail", "678")
        XCTAssertEqual(try FileTail.append(tail, to: start, at: 5), 8)
        XCTAssertEqual(try String(contentsOf: start, encoding: .utf8), "12345678")
    }

    func testShorterStartIsRefused() throws {
        let start = try file("1.part", "123"), tail = try file("tail", "678")
        XCTAssertNil(try FileTail.append(tail, to: start, at: 5))
        XCTAssertEqual(try String(contentsOf: start, encoding: .utf8), "123")
    }

    // MARK: Several connections

    private final class Server: @unchecked Sendable {
        let body: Data
        private let lock = NSLock()
        private var failures: Int
        init(_ body: Data, failures: Int = 0) { self.body = body; self.failures = failures }

        func answer(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let range = req.value(forHTTPHeaderField: "Range")!.dropFirst(6).split(separator: "-").map { Int($0)! }
            // Later pieces come first.
            try await Task.sleep(nanoseconds: UInt64.random(in: 0...3_000_000))
            let fail = lock.withLock { if failures > 0, range[0] > 0 { failures -= 1; return true } else { return false } }
            if fail { throw URLError(.networkConnectionLost) }
            func http(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
                HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            }
            guard range[0] < body.count else { return (Data(), http(416)) }
            let end = min(range[1] + 1, body.count)
            return (body.subdata(in: range[0]..<end), http(206, ["Content-Range": "bytes \(range[0])-\(end - 1)/\(body.count)"]))
        }
    }

    @MainActor
    private func fetch(_ server: Server, _ others: Server..., into file: URL) async -> RangeFetcher.Outcome {
        let all = [server] + others
        let urls = all.indices.map { URL(string: "https://s\($0).invalid/v.mp4")! }
        let f = PartsFetcher(urls: urls, file: file, from: DownloadManager.size(file),
                             headers: [:], pieceSize: 100, get: { req, _ in try await all[urls.firstIndex(of: req.url!)!].answer(req) })
        return await f.run { _, _ in }
    }

    private let body = Data((0..<5_037).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 256) })

    @MainActor
    func testPiecesMakeTheSameFile() async throws {
        let file = dir.appendingPathComponent("1.part")
        guard case .done(let n) = await fetch(Server(body), into: file) else { return XCTFail() }
        XCTAssertEqual(n, 5_037)
        XCTAssertEqual(try Data(contentsOf: file), body)
    }

    @MainActor
    func testGoesOnFromWhatIsThereAndAsksDroppedPiecesAgain() async throws {
        let file = dir.appendingPathComponent("1.part")
        try body.prefix(1_234).write(to: file)
        guard case .done = await fetch(Server(body, failures: 2), into: file) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: file), body)
        // Already whole.
        guard case .done(5_037) = await fetch(Server(body), into: file) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: file), body)
    }

    /// One server has another file of that name: it is left out.
    @MainActor
    func testServersWithTheSameFileShareIt() async throws {
        let file = dir.appendingPathComponent("1.part")
        guard case .done = await fetch(Server(body), Server(body.prefix(900)), Server(body), into: file) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: file), body)
    }

    /// The connection is gone: what is on disk is the file's start, without gaps.
    @MainActor
    func testLostConnectionLeavesAWholeStart() async throws {
        let file = dir.appendingPathComponent("1.part")
        guard case .failed = await fetch(Server(body, failures: 1_000), into: file) else { return XCTFail() }
        let kept = try Data(contentsOf: file)
        XCTAssertEqual(kept, body.prefix(kept.count))
    }
}
