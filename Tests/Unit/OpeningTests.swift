import AVFoundation
import Network
import XCTest
@testable import AnimeLib

/// How fast an episode opens when some of its servers are down.
@MainActor
final class OpeningTests: XCTestCase {
    private var video: URL!
    private var m: PlayerModel!
    private var servers: [FakeServer] = []
    /// A new one each time: nothing of it is on the phone yet.
    private let id = 990_000_000 + Int.random(in: 0..<999_999)

    override func setUp() async throws {
        video = try await TestVideo.make(seconds: 60)
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1}"#.utf8)), index: 0))
        m = PlayerModel(anime: Anime(slug: "test--opening", title: "Тест", cover: nil), episodes: [e], episode: e)
        m.player.isMuted = true
        m.manualWatched = true
    }

    override func tearDown() async throws {
        m.stop()
        SmartCache.shared.playerNeed = nil
        servers.forEach { $0.stop() }
        API.testServers = nil
        SmartCache.shared.dropForTests(id)
        try? FileManager.default.removeItem(at: video)
    }

    /// Seconds from the press until the video stands ready at its spot.
    private func open(_ kinds: [FakeServer.Kind]) async throws -> Double {
        let data = try Data(contentsOf: video)
        // The first server was the best one until now, as on a phone in use.
        let past = [try await FakeServer(.good, data: data), try await FakeServer(.hangs, data: data)]
        servers += past
        ["localhost", "127.0.0.1", "::1"].forEach { VideoWarmup.shared.forget($0) }
        _ = await VideoWarmup.shared.fastestFirst(zip(["localhost", "127.0.0.1"], past).map { URL(string: "http://\($0):\($1.port)/\(id).mp4")! })
        // Names of their own: the app tells the servers apart by them.
        let hosts = ["localhost", "127.0.0.1", "[::1]"]
        var list: [String] = []
        for (n, kind) in kinds.enumerated() {
            let s = try await FakeServer(kind, data: data)
            servers.append(s)
            list.append("http://\(hosts[n]):\(s.port)")
        }
        API.testServers = list
        let t = try XCTUnwrap(Translation(try JSON.parse(Data(
            #"{"id":1,"player":"Animelib","team":{"id":7,"name":"Тест"},"video":{"quality":[{"href":"/test-\#(UUID().uuidString).mp4","quality":720}]}}"#.utf8))))
        m.translations = [t]
        m.openedAt = Date()
        let began = Date()
        await m.play(t, at: 0)
        while m.settledAt == nil, Date().timeIntervalSince(began) < 40 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let took = Date().timeIntervalSince(began)
        // The picture moves (the test has no screen to tell it).
        m.waitingFirstFrame = false
        print("OPENED \(kinds) in \(String(format: "%.1f", took)) s")
        return took
    }

    func testRefusingServerDoesNotHoldTheVideo() async throws {
        let took = try await open([.refuses, .good])
        XCTAssertLessThan(took, 3)
    }

    /// The user's case: one refuses, one hangs, the third has the file.
    func testRefusingAndHangingServersDoNotHoldTheVideo() async throws {
        let took = try await open([.refuses, .hangs, .good])
        XCTAssertLessThan(took, 3)
    }

    func testHangingServerDoesNotHoldTheVideo() async throws {
        let took = try await open([.hangs, .good])
        XCTAssertLessThan(took, 3)
    }

    /// Gives the first bytes and then nothing: moves on by itself.
    func testServerThatBreaksAfterTheCheck() async throws {
        let took = try await open([.refusesAfterCheck, .slow])
        XCTAssertLessThan(took, 2)
    }

    /// What loads in the background stands from the press to the picture.
    func testBackgroundLoadsWaitWhileOpening() async throws {
        let load = FakeLoad()
        var on = true
        defer { on = false }
        SmartCache.shared.playerNeed = nil
        SmartCache.shared.gate(load, while: { on })
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(load.isSuspended)
        var movedWhileOpening = false
        let watch = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            while !Task.isCancelled, self.m.settledAt == nil {
                if !load.isSuspended { movedWhileOpening = true }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        // Frames, sound and the next episode ask this way.
        var wentOn = false
        let later = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            await SmartCache.shared.playerFirst()
            wentOn = true
        }
        _ = try await open([.slow, .slow])
        XCTAssertFalse(wentOn, "only once the video runs with some ahead")
        await later.value
        watch.cancel()
        XCTAssertFalse(movedWhileOpening)
        for _ in 0..<600 where load.isSuspended { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(load.isSuspended, "it goes on once the video has enough ahead")
    }
}

private final class FakeLoad: PausableFetch {
    var isSuspended = false
    func suspend() { isSuspended = true }
    func resume() { isSuspended = false }
}

/// A video server on this machine.
final class FakeServer: @unchecked Sendable {
    enum Kind { case good, slow, refuses, hangs, refusesAfterCheck }
    private let kind: Kind, data: Data
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-server")
    private var open: [NWConnection] = []
    private(set) var port: UInt16 = 0

    init(_ kind: Kind, data: Data) async throws {
        self.kind = kind
        self.data = data
        listener = try NWListener(using: .tcp)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { c.resume() } }
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                self.open.append(conn)
                conn.start(queue: self.queue)
                self.read(conn, Data())
            }
            listener.start(queue: queue)
        }
        port = listener.port!.rawValue
    }

    func stop() { queue.async { self.listener.cancel(); self.open.forEach { $0.cancel() } } }

    private func read(_ conn: NWConnection, _ had: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, done, error in
            guard let self, let d, error == nil else { return }
            let all = had + d
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return self.read(conn, all) }
            self.answer(conn, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            self.read(conn, Data(all[end.upperBound...]))
        }
    }

    private func answer(_ conn: NWConnection, _ request: String) {
        let line = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") }
        let r = line.map { $0.dropFirst(13).split(separator: "-").compactMap { Int($0) } } ?? [0]
        let from = r[0], to = min(r.count > 1 ? r[1] : data.count - 1, data.count - 1)
        let check = from == 0 && to == 63
        switch kind {
        case .hangs: return
        case .refuses: return send(conn, "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n", Data(), 0)
        case .refusesAfterCheck where !check:
            return send(conn, "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\n\r\n", Data(), 0)
        default: break
        }
        guard from <= to else { return send(conn, "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\n\r\n", Data(), 0) }
        send(conn, "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
             + "Content-Range: bytes \(from)-\(to)/\(data.count)\r\nContent-Length: \(to - from + 1)\r\n\r\n",
             data[from...to], kind == .slow ? 0.4 : 0)
    }

    private func send(_ conn: NWConnection, _ head: String, _ body: Data, _ delay: Double) {
        queue.asyncAfter(deadline: .now() + delay) { conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in }) }
    }
}
