import AVFoundation
import XCTest
@testable import AnimeLib

/// «Пропуски» stayed on «Ищу, по звуку тоже…» for minutes (Чёрный клевер 2,
/// episode 13, Kodik, 2.59.2): the sound came slowly from the server behind
/// the video, and the whole file that came to the phone meanwhile wasn't used.
@MainActor
final class SoundFromArrivedFileTests: XCTestCase {
    private let ids = { let n = 970_000_000 + Int.random(in: 0..<999_999) * 3; return [n, n + 1, n + 2] }()
    private let dub = #"{"id":78,"player":"Animelib","team":{"id":990078,"name":"Тест"},"translation_type":{"id":2},"video":{"quality":[{"href":"https://hold.test/x.mp4","quality":720}]}}"#

    private let wasOn = UserDefaults.standard.object(forKey: SmartCache.Key.enabled)

    override func setUp() { URLProtocol.registerClass(HoldingServer.self) }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(HoldingServer.self)
        HoldingServer.release()
        for id in ids { SmartCache.shared.remove(id) }
        UserDefaults.standard.set(wasOn, forKey: SmartCache.Key.enabled)
    }

    private func tune(_ seconds: Int, seed: UInt64) -> [Float] {
        var s = seed
        func next() -> Double {
            s = s &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(s >> 33) / Double(1 << 31)
        }
        var out: [Float] = []
        out.reserveCapacity(seconds * 8000)
        for _ in 0..<(seconds * 4) {
            let f = (0..<3).map { _ in 150 + next() * 2800 }
            for i in 0..<2000 {
                let t = Double(i) / 8000
                out.append(Float(f.reduce(0) { $0 + sin(2 * .pi * $1 * t) } * 0.2))
            }
        }
        return out
    }

    private func write(_ samples: [Float], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 8000,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: buffer)
    }

    func testFileThatCameMeanwhileIsUsed() async throws {
        UserDefaults.standard.set(true, forKey: SmartCache.Key.enabled)
        let t = try XCTUnwrap(Translation(JSON.parse(Data(dub.utf8))))
        let opening = tune(85, seed: 17), ending = tune(85, seed: 19)
        func episode(_ n: Int) throws -> [Float] {
            let s = UInt64(300 + n * 10)
            return tune(60, seed: s) + opening + tune(500, seed: s + 1) + ending + tune(20, seed: s + 2)
        }
        // The neighbours are on the phone; the episode on screen isn't yet.
        for (n, id) in ids.enumerated() where n != 1 {
            let name = "test-\(id).wav"
            try write(try episode(n), to: SmartCache.folder().appendingPathComponent(name))
            SmartCache.shared.putForTests(.init(
                id: id, translationId: 78, quality: 720, slug: "test--arrived", animeTitle: "Тест", episodeNumber: "\(n + 1)",
                team: "Тест", file: name, size: 1, received: 1, complete: true, added: Date(), lastUsed: Date(), translation: t))
        }
        let episodes = try (1...3).map { n in
            try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(ids[n - 1]),"number":"\#(n)","item_number":\#(n)}"#.utf8)), index: n - 1))
        }
        let started = Date()
        let search = Task { await SkipDetector.shared.segments(slug: "test--arrived", episodes: episodes, episode: episodes[1], translation: t) }
        // The server holds the sound back; meanwhile the stream of the
        // episode on screen puts its whole file on the phone.
        try await HoldingServer.asked()
        let name = "test-\(ids[1]).wav"
        try write(try episode(1), to: SmartCache.folder().appendingPathComponent(name))
        SmartCache.shared.registerStream(StreamMeta(episodeId: ids[1], translationId: 78, quality: 720, slug: "test--arrived",
                                                    animeTitle: "Тест", episodeNumber: "2", team: "Тест", translation: t),
                                         file: name, size: 1)
        let found = await search.value
        let secs = Date().timeIntervalSince(started)
        XCTAssertLessThan(secs, 10, "not waiting for the server")
        let marks = try XCTUnwrap(found)
        let op = try XCTUnwrap(marks.first { $0.kind == .opening })
        XCTAssertEqual(op.from, 60, accuracy: 3)
        XCTAssertEqual(op.to, 145, accuracy: 3)
    }
}

/// Never answers until let go.
private final class HoldingServer: URLProtocol {
    nonisolated(unsafe) private static var held: [HoldingServer] = []
    nonisolated(unsafe) private static var count = 0
    private static let lock = NSLock()

    static func release() {
        let all = lock.withLock { let a = held; held = []; count = 0; return a }
        for p in all { p.client?.urlProtocol(p, didFailWithError: URLError(.cancelled)) }
    }

    /// Waits for the first request.
    static func asked() async throws {
        for _ in 0..<200 where lock.withLock({ count }) == 0 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertGreaterThan(lock.withLock { count }, 0, "the server was asked")
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "hold.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.held.append(self); Self.count += 1 } }
    override func stopLoading() { Self.lock.withLock { Self.held.removeAll { $0 === self } } }
}
