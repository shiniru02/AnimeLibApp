import AVFoundation
import Network
import XCTest
@testable import AnimeLib

/// An episode from Kodik goes through the cache as AnimeLib's do: it comes to
/// the phone whole while it plays, and the next ones ahead (2.58.5).
@MainActor
final class KodikCacheTests: XCTestCase {
    private let id = 980_000_000 + Int.random(in: 0..<9_000_000)
    private var anime: Anime!
    private var episode: Episode!
    private var dub: Translation!
    private var m: PlayerModel!
    private var data = Data()
    private var server: KodikServer!
    private var keep: ((URL, Bool) async -> [Int: URL]?)!
    /// Every question to Kodik: was a new link asked for.
    private var asked: [Bool] = []
    private var kodikSilent = false

    override func setUp() async throws {
        let video = try await TestVideo.make(seconds: 60)
        // As long as a real one takes several pieces: padded at the end.
        let pad = 6_000_000
        data = try Data(contentsOf: video) + withUnsafeBytes(of: UInt32(pad).bigEndian) { Data($0) } + Data("free".utf8)
            + Data((0..<(pad - 8)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try FileManager.default.removeItem(at: video)
        anime = Anime(slug: "test-kodik-\(UUID().uuidString)", title: "T", cover: nil)
        episode = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1}"#.utf8)), index: 0))
        dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":78,"player":"Kodik","src":"//kodik.invalid/x","team":{"id":7,"name":"Тест"}}"#.utf8))))
        keep = PlayerModel.kodikLinks
        PlayerModel.kodikLinks = { [weak self, keep] page, fresh in
            guard page.host == "kodik.invalid" else { return await keep!(page, fresh) }
            guard let self else { return nil }
            self.asked.append(fresh)
            return self.kodikSilent ? nil : [720: self.server.link(fresh: fresh)]
        }
        m = PlayerModel(anime: anime, episodes: [episode], episode: episode)
        m.adopt(AVPlayer())
        m.player.isMuted = true
        // Marked by hand: nothing is recorded or sent anywhere.
        m.manualWatched = true
        m.translations = [dub]
    }

    override func tearDown() async throws {
        m.stop()
        PlayerModel.kodikLinks = keep
        server?.stop()
        SmartCache.shared.dropForTests(id)
        SmartCache.shared.playerNeed = nil
    }

    private var saved: URL? { SmartCache.shared.file(episode: id, translation: 78, quality: 720) }

    private func play(_ kind: KodikServer.Kind) async throws {
        server = try await KodikServer(kind, data: data, stream: TestStream())
        await m.play(dub, at: nil)
        await wait("it plays", 15) { self.m.currentTime > 0.5 }
    }

    private func savedWhole(_ seconds: Double) async throws {
        await wait("the episode is on the phone", seconds) { self.saved != nil }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved)), data)
    }

    func testComesWholeOverSeveralConnections() async throws {
        try await play(.good)
        try await savedWhole(15)
        XCTAssertGreaterThan(server.most, 1)
        m.seek(50)
        await wait("a seek plays from the phone", 2) { self.m.currentTime > 50.2 }
    }

    /// The link goes out of date half way: the viewer sees nothing of it.
    func testOldLinkIsReplacedUnseen() async throws {
        try await play(.expires(after: 2_000_000))
        let item = m.player.currentItem
        try await savedWhole(20)
        XCTAssertEqual(asked.filter { $0 }.count, 1)
        XCTAssertTrue(m.player.currentItem === item, "the video wasn't opened anew")
    }

    func testServerAllowingTwoConnections() async throws {
        try await play(.allows(2))
        try await savedWhole(25)
    }

    /// One answer never comes: its piece is asked for again.
    func testSilentConnection() async throws {
        try await play(.silentOnce)
        try await savedWhole(25)
    }

    /// The first connection opened says nothing: the next one is tried soon.
    func testSilentConnectionWhileOpening() async throws {
        let began = Date()
        try await play(.silentFirst)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        XCTAssertTrue(StreamCache.isStream(m.player.currentItem?.asset))
        try await savedWhole(20)
    }

    /// Kodik drops new connections when many come in a row: few are opened, and kept.
    func testFewConnectionsAreOpened() async throws {
        try await play(.good)
        m.seek(40)
        try await savedWhole(20)
        XCTAssertLessThanOrEqual(server.connected, KodikLines.count + 1, "one is for the stream's link")
    }

    /// The file isn't given, the stream is: it plays as before.
    func testStreamPlaysWhenTheFileIsRefused() async throws {
        try await play(.streamOnly)
        XCTAssertFalse(StreamCache.isStream(m.player.currentItem?.asset))
        XCTAssertEqual(m.mode, .native)
    }

    func testNextEpisodeComesAheadAndPlaysWithoutKodik() async throws {
        server = try await KodikServer(.expires(after: 3_000_000), data: data, stream: TestStream())
        API.shared.answerForTests(id, [dub])
        let done = await SmartCache.shared.fetchForTests(anime, episode)
        XCTAssertEqual(done, true)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved)), data)
        XCTAssertTrue(asked.contains(true), "the old link was replaced")
        kodikSilent = true
        XCTAssertTrue(SmartCache.shared.startsAtOnce(id))
        await m.play(dub, at: nil)
        await wait("it plays from the phone", 3) { self.m.currentTime > 0.5 }
        XCTAssertEqual((m.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL, true)
    }

    private func wait(_ what: String, _ seconds: Double, _ ok: () -> Bool) async {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            if ok() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("never happened: \(what)")
    }
}

/// Kodik's server: the stream, and the whole file behind it. 1 MB/s for each connection.
final class KodikServer: @unchecked Sendable {
    /// `trickle`: an answer comes bit by bit at that speed, as a real server's.
    enum Kind { case good, expires(after: Int), allows(Int), silentOnce, silentFirst, streamOnly, trickle }
    private let kind: Kind, data: Data, stream: TestStream
    private let listener: NWListener
    private let queue = DispatchQueue(label: "kodik-server")
    private let lock = NSLock()
    private var open: [NWConnection] = []
    private var port: UInt16 = 0
    private var version = 1, given = 0, busy = 0, peak = 0, silenced = false
    /// Files being given at once, at most.
    var most: Int { lock.withLock { peak } }
    var connected: Int { queue.sync { open.count } }

    init(_ kind: Kind, data: Data, stream: TestStream) async throws {
        self.kind = kind
        self.data = data
        self.stream = stream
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

    func link(fresh: Bool) -> URL {
        let v = lock.withLock { if fresh { version += 1 }; return version }
        return URL(string: "http://127.0.0.1:\(port)/\(v)/720.mp4:hls:manifest.m3u8")!
    }

    func stop() { queue.async { self.listener.cancel(); self.open.forEach { $0.cancel() } } }

    private func read(_ conn: NWConnection, _ had: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, _, error in
            guard let self, let d, error == nil else { return }
            let all = had + d
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return self.read(conn, all) }
            self.answer(conn, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            self.read(conn, Data(all[end.upperBound...]))
        }
    }

    private func reply(_ conn: NWConnection, _ status: String, _ head: String = "", _ body: Data = Data(), then: @escaping @Sendable () -> Void = {}) {
        conn.send(content: Data("HTTP/1.1 \(status)\r\n\(head)Content-Length: \(body.count)\r\n\r\n".utf8) + body,
                  completion: .contentProcessed { _ in then() })
    }

    private func answer(_ conn: NWConnection, _ request: String) {
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        if name.hasSuffix(".m3u8") {
            return reply(conn, "200 OK", "Content-Type: application/vnd.apple.mpegurl\r\n", Data(stream.list.utf8))
        }
        if name.hasSuffix(".ts") {
            guard let i = Int(name.dropLast(3)), stream.pieces.indices.contains(i) else { return reply(conn, "404 Not Found") }
            return reply(conn, "200 OK", "Content-Type: video/mp2t\r\n", stream.pieces[i])
        }
        let line = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("range: bytes=") }
        let r = line.map { $0.dropFirst(13).split(separator: "-").compactMap { Int($0) } } ?? [0]
        let from = r[0], to = min(r.count > 1 ? r[1] : data.count - 1, data.count - 1)
        switch kind {
        case .streamOnly: return reply(conn, "403 Forbidden")
        case .expires(let after) where path.hasPrefix("/1/") && given >= after: return reply(conn, "403 Forbidden")
        case .allows(let n) where busy >= n: return reply(conn, "503 Service Unavailable")
        case .silentFirst where !silenced:
            silenced = true
            return
        case .silentOnce where !silenced && from > 1_000_000:
            silenced = true
            return
        default: break
        }
        guard from <= to else { return reply(conn, "416 Range Not Satisfiable") }
        given += to - from + 1
        busy += 1
        lock.withLock { peak = max(peak, busy) }
        let body = data[from...to], size = data.count
        if case .trickle = kind {
            let head = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
                + "Content-Range: bytes \(from)-\(to)/\(size)\r\nContent-Length: \(body.count)\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
            return trickle(conn, Data(body))
        }
        queue.asyncAfter(deadline: .now() + Double(body.count) / 1_000_000) { [weak self] in
            guard let self else { return }
            self.busy -= 1
            self.reply(conn, "206 Partial Content", "Content-Type: video/mp4\r\nAccept-Ranges: bytes\r\n"
                       + "Content-Range: bytes \(from)-\(to)/\(size)\r\n", Data(body))
        }
    }

    /// 100 KB every 0.1 s.
    private func trickle(_ conn: NWConnection, _ rest: Data) {
        guard !rest.isEmpty else { busy -= 1; return }
        let n = min(100_000, rest.count)
        conn.send(content: rest.prefix(n), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { self?.busy -= 1; return }
            self.queue.asyncAfter(deadline: .now() + 0.1) { self.trickle(conn, Data(rest.dropFirst(n))) }
        })
    }
}
