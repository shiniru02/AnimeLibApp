import AVFoundation
import XCTest
@testable import AnimeLib

/// The marks of cached episodes are found from their files on the phone:
/// no internet is needed for them or their neighbours.
@MainActor
final class SkipsAheadTests: XCTestCase {
    /// New ones each time: what an earlier run found is kept by the app.
    private let ids = { let n = 980_000_000 + Int.random(in: 0..<999_999) * 3; return [n, n + 1, n + 2] }()
    private let dub = #"{"id":77,"player":"Animelib","team":{"id":990077,"name":"Тест"},"translation_type":{"id":2},"video":{"quality":[{"href":"/x.mp4","quality":720}]}}"#

    /// Notes at random: the same seed gives the same tune.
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

    override func tearDown() async throws {
        for id in ids { SmartCache.shared.remove(id) }
    }

    func testMarksComeFromTheCachedFiles() async throws {
        let t = try XCTUnwrap(Translation(JSON.parse(Data(dub.utf8))))
        let opening = tune(85, seed: 7), ending = tune(85, seed: 9)
        for (n, id) in ids.enumerated() {
            let s = UInt64(100 + n * 10)
            let name = "test-\(id).wav"
            // 60 s of its own, the opening, its own, the ending, 20 s more.
            try write(tune(60, seed: s) + opening + tune(500, seed: s + 1) + ending + tune(20, seed: s + 2),
                      to: SmartCache.folder().appendingPathComponent(name))
            SmartCache.shared.putForTests(.init(
                id: id, translationId: 77, quality: 720, slug: "test--ahead", animeTitle: "Тест", episodeNumber: "\(n + 1)",
                team: "Тест", file: name, size: 1, received: 1, complete: true, added: Date(), lastUsed: Date(), translation: t))
        }
        let episodes = SmartCache.episodes(of: SmartCache.shared.sortedEntries.filter { ids.contains($0.id) })
        XCTAssertEqual(episodes.map(\.id), ids)
        let found = await SkipDetector.shared.segments(slug: "test--ahead", episodes: episodes, episode: episodes[1], translation: t)
        let marks = try XCTUnwrap(found, "the files on the phone are enough")
        let op = try XCTUnwrap(marks.first { $0.kind == .opening }), ed = try XCTUnwrap(marks.first { $0.kind == .ending })
        XCTAssertEqual(op.from, 60, accuracy: 3)
        XCTAssertEqual(op.to, 145, accuracy: 3)
        XCTAssertEqual(ed.from, 645, accuracy: 3)
    }

    /// Two episodes looked for at once read the neighbour they share once.
    func testSharedNeighbourIsReadOnce() async throws {
        let t = try XCTUnwrap(Translation(JSON.parse(Data(dub.utf8))))
        for (n, id) in ids.enumerated() {
            let name = "test-\(id).wav"
            try write(tune(400, seed: UInt64(500 + n)), to: SmartCache.folder().appendingPathComponent(name))
            for part in ["head", "headLate", "tail", "quick"] {
                try? FileManager.default.removeItem(at: SkipDetector.cacheFolder.appendingPathComponent(
                    "\(id)-\(SkipDetector.teamKey(t))-\(part).bin"))
            }
            SmartCache.shared.putForTests(.init(
                id: id, translationId: 77, quality: 720, slug: "test--once", animeTitle: "Тест", episodeNumber: "9\(n + 1)",
                team: "Тест", file: name, size: 1, received: 1, complete: true, added: Date(), lastUsed: Date(), translation: t))
        }
        let episodes = SmartCache.episodes(of: SmartCache.shared.sortedEntries.filter { ids.contains($0.id) })
        let before = Log.shared.lines.count
        async let a = SkipDetector.shared.segments(slug: "test--once", episodes: episodes, episode: episodes[0], translation: t)
        async let b = SkipDetector.shared.segments(slug: "test--once", episodes: episodes, episode: episodes[1], translation: t)
        _ = await (a, b)
        try await Task.sleep(nanoseconds: 300_000_000)
        let lines = Log.shared.lines.filter { $0.contains("серия 93, начало: звук") }
        XCTAssertEqual(lines.count, 1, "of \(Log.shared.lines.count - before): \(lines)")
    }

    /// Kept with the file for this dub only, and only by this search.
    func testMarksAreKeptWithTheFile() throws {
        let t = try XCTUnwrap(Translation(JSON.parse(Data(dub.utf8))))
        let other = try XCTUnwrap(Translation(JSON.parse(Data(dub.replacingOccurrences(of: "\"id\":77", with: "\"id\":78").utf8))))
        let mark = SkipSegment(kind: .opening, from: 60, to: 145, source: "сайт")
        var e = SmartCache.Entry(id: ids[0], translationId: 77, quality: 720, slug: "test--ahead", animeTitle: "Тест",
                                 episodeNumber: "1", team: "Тест", file: "none.mp4", size: 1, received: 1, complete: true,
                                 added: Date(), lastUsed: Date(), translation: t, skips: [mark], skipsBy: SkipDetector.algorithm)
        e = try JSONDecoder().decode(SmartCache.Entry.self, from: JSONEncoder().encode(e))
        SmartCache.shared.putForTests(e)
        XCTAssertEqual(SkipsAhead.saved(ids[0], t), [mark])
        XCTAssertNil(SkipsAhead.saved(ids[0], other))
        e.skipsBy = SkipDetector.algorithm - 1
        SmartCache.shared.putForTests(e)
        XCTAssertNil(SkipsAhead.saved(ids[0], t), "an older search: looked for again")
    }
}
