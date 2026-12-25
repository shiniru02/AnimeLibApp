import AVFoundation
import Network
import XCTest
@testable import AnimeLib

/// Kodik's server stops sending in the middle of an episode: a new link is
/// asked for while the video still runs, and it goes on soon after the data
/// ends.
@MainActor
final class SilentServerTests: XCTestCase {
    func testNewLinkIsReadyBeforeTheVideoStops() async throws {
        let stream = try TestStream()
        // 24 s come, then every request hangs.
        let silent = try await StreamServer(stream, upTo: 12), good = try await StreamServer(stream, upTo: .max)
        let keep = PlayerModel.kodikLinks
        defer { silent.stop(); good.stop(); PlayerModel.kodikLinks = keep }
        var fresh = 0
        PlayerModel.kodikLinks = { page, again in
            guard page.host == "kodik.invalid" else { return await keep(page, again) }
            if again { fresh += 1 }
            return [720: URL(string: "http://127.0.0.1:\((again ? good : silent).port)/v.m3u8")!]
        }
        let t = try XCTUnwrap(Translation(try JSON.parse(Data(
            #"{"id":1,"player":"Kodik","src":"//kodik.invalid/x","team":{"id":7,"name":"Тест"}}"#.utf8))))
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":1,"number":"1","item_number":1}"#.utf8)), index: 0))
        let m = PlayerModel(anime: Anime(slug: "test", title: "Тест", cover: nil), episodes: [e], episode: e)
        // Followed as in the app: its time, and the data running out.
        m.adopt(AVPlayer())
        m.player.isMuted = true
        let stall = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { m.stalled(item) }
        }
        defer { NotificationCenter.default.removeObserver(stall) }
        // Marked by hand: nothing is recorded or sent anywhere.
        m.manualWatched = true
        m.translations = [t]
        defer { m.player.replaceCurrentItem(with: nil) }
        await m.play(t, at: nil)
        await wait("it plays", 10) { m.currentTime > 1 }
        let first = m.player.currentItem
        func loaded() -> Double {
            m.player.currentItem.map { m.currentTime + VideoWarmup.buffered($0) } ?? 0
        }
        await wait("half of it came", 5) { loaded() > 20 }
        let end = loaded()
        print("loaded up to \(end)")
        XCTAssertTrue((15...45).contains(end), "\(end)")
        await wait("a new link was asked for ahead", 14) { fresh == 1 }
        XCTAssertTrue(m.player.currentItem === first, "the video wasn't touched for it")
        XCTAssertGreaterThan(m.player.rate, 0)
        XCTAssertEqual(first?.preferredForwardBufferDuration, 120, "two minutes are held ahead")

        m.seek(end - 3)
        await wait("near the end of the data", 5) { m.currentTime > end - 1.5 }
        let from = Date()
        await wait("the video goes on past it", 9) { m.currentTime > end + 1 }
        print("went on in \(Date().timeIntervalSince(from)) s")
        XCTAssertEqual(fresh, 1, "from the link kept ready")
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

/// A minute of silence cut into pieces of 2 s, as Kodik gives it.
struct TestStream {
    var list = ""
    var pieces: [Data] = []

    init() throws {
        let whole = try TestData.data("quiet-stream", "bin")
        for line in String(decoding: try TestData.data("quiet-stream-list", "bin"), as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("#EXT-X-BYTERANGE:") {
                let r = line.dropFirst(17).split(separator: "@").compactMap { Int($0) }
                pieces.append(whole.subdata(in: r[1]..<(r[1] + r[0])))
            } else {
                list += (line.hasPrefix("#") ? String(line) : "\(pieces.count - 1).ts") + "\n"
            }
        }
    }
}

/// Gives the stream's pieces before `upTo`; asked for a later one, it says nothing.
final class StreamServer: @unchecked Sendable {
    private let stream: TestStream, upTo: Int
    private let listener: NWListener
    private let queue = DispatchQueue(label: "stream-server")
    private var open: [NWConnection] = []
    private(set) var port: UInt16 = 0

    init(_ stream: TestStream, upTo: Int) async throws {
        self.stream = stream
        self.upTo = upTo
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
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] d, _, _, error in
            guard let self, let d, error == nil else { return }
            let all = had + d
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { return self.read(conn, all) }
            self.answer(conn, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            self.read(conn, Data(all[end.upperBound...]))
        }
    }

    private func answer(_ conn: NWConnection, _ request: String) {
        let name = request.split(separator: " ").dropFirst().first.map { $0.dropFirst() } ?? ""
        let type: String, body: Data
        if name.hasSuffix(".m3u8") {
            (type, body) = ("application/vnd.apple.mpegurl", Data(stream.list.utf8))
        } else {
            guard let i = Int(name.prefix { $0.isNumber }), i < upTo, stream.pieces.indices.contains(i) else { return }
            (type, body) = ("video/mp2t", stream.pieces[i])
        }
        conn.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body,
                  completion: .contentProcessed { _ in })
    }
}
