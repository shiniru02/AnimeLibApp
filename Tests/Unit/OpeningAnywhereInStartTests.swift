import AVFoundation
import XCTest
@testable import AnimeLib

/// One Piece's opening stands at 0:15 in one episode, at 4:14 or 5:05 in
/// the next (2.59.4, Shachiburi 825–827): the start (0–5:00) and the late
/// window (4:20–9:20) were compared only with the same window of the
/// neighbours, so 825's opening wasn't found and 827's ended at 4:59, not 6:04.
@MainActor
final class OpeningAnywhereInStartTests: XCTestCase {
    private let wasOn = UserDefaults.standard.object(forKey: SmartCache.Key.enabled)
    private var ids: [Int] = []
    private var slug = ""

    override func tearDown() async throws {
        for id in ids { SmartCache.shared.remove(id) }
        UserDefaults.standard.set(wasOn, forKey: SmartCache.Key.enabled)
        // What the search remembered of the made-up title.
        let folder = SkipDetector.patternFolder
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.contains(slug) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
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

    /// Three episodes on the phone, 16 min each; the opening (110 s) starts
    /// at `at[n]` in episode n. Returns what was found in the middle one.
    private func search(_ at: [Int]) async throws -> [SkipSegment] {
        UserDefaults.standard.set(true, forKey: SmartCache.Key.enabled)
        let n0 = 960_000_000 + Int.random(in: 0..<999_999) * 3
        ids = [n0, n0 + 1, n0 + 2]
        slug = "test--late-opening-\(n0)"
        let dub = #"{"id":79,"player":"Animelib","team":{"id":990079,"name":"Тест"},"translation_type":{"id":2},"video":{"quality":[{"href":"https://none.test/x.mp4","quality":720}]}}"#
        let t = try XCTUnwrap(Translation(JSON.parse(Data(dub.utf8))))
        let opening = tune(110, seed: 23)
        for (n, id) in ids.enumerated() {
            let s = UInt64(500 + n * 10)
            let samples = tune(at[n], seed: s) + opening + tune(960 - 110 - at[n], seed: s + 1)
            let name = "test-\(id).wav"
            try write(samples, to: SmartCache.folder().appendingPathComponent(name))
            SmartCache.shared.putForTests(.init(
                id: id, translationId: 79, quality: 720, slug: slug, animeTitle: "Тест", episodeNumber: "\(n + 1)",
                team: "Тест", file: name, size: 1, received: 1, complete: true, added: Date(), lastUsed: Date(), translation: t))
        }
        let episodes = try (1...3).map { n in
            try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(ids[n - 1]),"number":"\#(n)","item_number":\#(n)}"#.utf8)), index: n - 1))
        }
        let found = await SkipDetector.shared.segments(slug: slug, episodes: episodes, episode: episodes[1], translation: t)
        return try XCTUnwrap(found)
    }

    /// 825: the opening only in the late window, the neighbours' at the start.
    func testOpeningAfterALongColdOpen() async throws {
        let marks = try await search([15, 305, 20])
        let op = try XCTUnwrap(marks.first { $0.kind == .opening }, "\(marks)")
        XCTAssertEqual(op.from, 305, accuracy: 3)
        XCTAssertEqual(op.to, 415, accuracy: 3)
    }

    /// 827: the opening across 5:00, the neighbours' at the start.
    func testOpeningAcrossTheStartsEnd() async throws {
        let marks = try await search([15, 254, 20])
        let op = try XCTUnwrap(marks.first { $0.kind == .opening }, "\(marks)")
        XCTAssertEqual(op.from, 254, accuracy: 3)
        XCTAssertEqual(op.to, 364, accuracy: 3)
    }
}
