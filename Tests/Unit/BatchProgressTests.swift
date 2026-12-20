import XCTest
@testable import AnimeLib

final class BatchProgressTests: XCTestCase {
    private let mb: Int64 = 1_000_000

    /// Five episodes of different sizes, two at a time, a size known only once
    /// its episode has begun: the percent is of all five and never goes back.
    func testFiveEpisodes() {
        let sizes: [Int64] = [200, 320, 180, 260, 240].map { $0 * mb }
        var parts = (1...5).map { BatchProgress.Part(id: $0, quality: 720) }
        var progress = BatchProgress()
        var last = progress.fraction(parts)
        XCTAssertEqual(last, 0)
        while !parts.allSatisfy(\.isDone) {
            for n in parts.indices.filter({ !parts[$0].isDone }).prefix(2) {
                parts[n].total = sizes[n]
                parts[n].received = min(parts[n].received + 4 * mb, sizes[n])
                parts[n].isDone = parts[n].received == sizes[n]
            }
            let now = progress.fraction(parts)
            XCTAssertGreaterThanOrEqual(now, last)
            XCTAssertLessThan(now - last, 0.05, "no jumps")
            if !parts.allSatisfy(\.isDone) { XCTAssertLessThan(now, 1, "100 % only at the end") }
            last = now
        }
        XCTAssertEqual(last, 1)
    }

    func testCountsBytesNotEpisodes() {
        var progress = BatchProgress()
        let parts = [BatchProgress.Part(id: 1, received: 100 * mb, total: 100 * mb, isDone: true),
                     BatchProgress.Part(id: 2, received: 0, total: 300 * mb)]
        XCTAssertEqual(progress.fraction(parts), 0.25, accuracy: 0.001)
    }

    /// The first file half here, four sizes unknown: a tenth, not a half or nothing.
    func testUnknownSizes() {
        var progress = BatchProgress()
        var parts = (1...5).map { BatchProgress.Part(id: $0) }
        parts[0].total = 200 * mb
        parts[0].received = 100 * mb
        XCTAssertEqual(progress.fraction(parts), 0.1, accuracy: 0.001)
    }

    func testHoldsWhenAFileStartsAgainAndDropsForNewEpisodes() {
        var progress = BatchProgress()
        var a = BatchProgress.Part(id: 1, received: 50 * mb, total: 100 * mb)
        XCTAssertEqual(progress.fraction([a]), 0.5, accuracy: 0.001)
        a.received = 0
        XCTAssertEqual(progress.fraction([a]), 0.5, accuracy: 0.001)
        a.received = 50 * mb
        XCTAssertEqual(progress.fraction([a, BatchProgress.Part(id: 2, total: 100 * mb)]), 0.25, accuracy: 0.001)
    }
}
