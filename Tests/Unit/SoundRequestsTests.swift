import XCTest
@testable import AnimeLib

/// Five minutes of sound come in a few big requests, not hundreds: each one
/// waits for the server.
final class SoundRequestsTests: XCTestCase {
    override func setUp() { ByteServer.asked = 0; URLProtocol.registerClass(ByteServer.self) }
    override func tearDown() { URLProtocol.unregisterClass(ByteServer.self) }

    func testFewRequests() async throws {
        // Sound and picture by turns, as the servers' files are laid out.
        let n = 3000
        let index = Mp4Audio.Index(
            url: URL(string: "https://bytes.test/x.mp4")!, length: 20_000_000, prefix: [], boxes: [], moovOffset: 0, moov: [], moovHeader: 8,
            timescale: 10, duration: 1400, times: (0..<n).map(Int64.init), sizes: Array(repeating: 300, count: n),
            offsets: (0..<n).map { Int64($0) * 5000 + Int64($0 * 7919 % 4000) }, fetched: 0)
        let piece = try await Mp4Audio.piece(index, from: 0, to: 298, headers: [:])
        defer { try? FileManager.default.removeItem(at: piece.file) }
        XCTAssertLessThanOrEqual(ByteServer.asked, 32)
        XCTAssertEqual(ByteServer.asked, piece.ranges)
        // Every sample is in its place.
        let h = try FileHandle(forReadingFrom: piece.file)
        for i in stride(from: 0, to: 2990, by: 373) {
            try h.seek(toOffset: UInt64(index.offsets[i]))
            XCTAssertEqual(try h.read(upToCount: 300), Data((0..<300).map { UInt8((Int(index.offsets[i]) + $0) % 251) }))
        }
    }

    @MainActor func testWaitsForNeighboursOnTheirWay() throws {
        let list = try (1...5).map { try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":\#($0),"number":"\#($0)","item_number":\#($0)}"#.utf8)), index: $0 - 1)) }
        XCTAssertTrue(SkipsAhead.waits(2, in: list, coming: [3]))
        XCTAssertFalse(SkipsAhead.waits(2, in: list, coming: [4, 5]), "only the ones beside it")
        XCTAssertFalse(SkipsAhead.waits(2, in: list, coming: []))
    }

    /// Episodes ahead go one at a time.
    @MainActor func testOneAtATime() async {
        var now = 0, most = 0
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<4 {
                g.addTask { @MainActor in
                    await SkipsAhead.inTurn {
                        now += 1; most = max(most, now)
                        try? await Task.sleep(nanoseconds: 20_000_000)
                        now -= 1
                    }
                }
            }
        }
        XCTAssertEqual(most, 1)
    }
}

private final class ByteServer: URLProtocol {
    nonisolated(unsafe) static var asked = 0
    private static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "bytes.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lock.withLock { Self.asked += 1 }
        let r = request.value(forHTTPHeaderField: "Range")!.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil,
                                                              headerFields: ["Content-Range": "bytes \(r[0])-\(r[1])/20000000"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((r[0]...r[1]).map { UInt8($0 % 251) }))
        client?.urlProtocolDidFinishLoading(self)
    }
}
