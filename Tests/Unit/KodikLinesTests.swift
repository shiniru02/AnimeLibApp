import XCTest
@testable import AnimeLib

/// Kodik's servers drop new connections once many were opened lately:
/// trying on and on kept them refused, and the video stood still (2.58.5).
final class KodikLinesTests: XCTestCase {
    /// Stands in for the server: the first `allows` connections stay, the
    /// others are held and dropped.
    private actor Server {
        let allows: Int
        private var open: Set<Int> = []
        private(set) var refused = 0
        private(set) var most = 0
        private var holding = 0

        private let holds: UInt64

        init(allows: Int, holds: Double = 0.3) {
            self.allows = allows
            self.holds = UInt64(holds * 1_000_000_000)
        }

        func answer(_ req: URLRequest, _ line: Int) async throws -> KodikLines.Answer {
            if !open.contains(line) {
                guard open.count < allows else {
                    refused += 1
                    holding += 1
                    most = max(most, holding)
                    try? await Task.sleep(nanoseconds: holds)
                    holding -= 1
                    throw URLError(.networkConnectionLost)
                }
                open.insert(line)
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
            return (Data(count: 10), HTTPURLResponse(url: req.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func ask(_ lines: KodikLines, _ count: Int, tries: Int = 5) async -> Int {
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<count {
                group.addTask {
                    // Asked again, as the cache does.
                    for _ in 0..<tries {
                        if (try? await lines.get(URLRequest(url: URL(string: "https://kodik.test/a.mp4")!), turn: .player)) != nil { return true }
                    }
                    return false
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
    }

    /// One connection is let in: it does all the work, and the server isn't
    /// asked for another again and again.
    func testRefusedConnectionsAreLeftAlone() async {
        let server = Server(allows: 1)
        let lines = KodikLines { try await server.answer($0, $1) }
        let came = await ask(lines, 200)
        XCTAssertEqual(came, 200)
        let refused = await server.refused
        XCTAssertLessThanOrEqual(refused, 4)
    }

    /// None is let in: the one asking hears of it, or the player would never
    /// turn to another way.
    func testRefusalIsTold() async {
        let server = Server(allows: 0, holds: 3)
        let lines = KodikLines { try await server.answer($0, $1) }
        let began = Date()
        let came = await ask(lines, 1, tries: 1)
        XCTAssertEqual(came, 0)
        XCTAssertLessThan(Date().timeIntervalSince(began), 8)
    }

    /// The only open connection goes silent: another is opened soon, the
    /// piece doesn't wait for the silent one to give up (2.59.3: 10 s).
    func testSilentOpenConnectionIsLeftSoon() async throws {
        actor Silent {
            private var asked = 0
            func answer(_ req: URLRequest, _ line: Int) async throws -> KodikLines.Answer {
                asked += 1
                if asked == 2 {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    throw URLError(.timedOut)
                }
                return (Data(count: 10), HTTPURLResponse(url: req.url!, statusCode: 206, httpVersion: nil, headerFields: nil)!)
            }
        }
        let server = Silent()
        let lines = KodikLines { try await server.answer($0, $1) }
        let req = URLRequest(url: URL(string: "https://kodik.test/a.mp4")!)
        _ = try await lines.get(req, turn: .player)
        let began = Date()
        _ = try await lines.get(req, turn: .player)
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
    }

    /// None is let in: two at most are tried at a time.
    func testFewAreTriedWhenAllAreRefused() async {
        let server = Server(allows: 0, holds: 3)
        let lines = KodikLines { try await server.answer($0, $1) }
        _ = await ask(lines, 3, tries: 1)
        let most = await server.most
        XCTAssertLessThanOrEqual(most, 2)
    }
}
