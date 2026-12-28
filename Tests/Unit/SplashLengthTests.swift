import XCTest
@testable import AnimeLib

/// «Заставка 0:00–0:02» came out on «Чёрный клевер 2» 1 (2.59.11): two
/// seconds alike at the start aren't a studio's splash.
final class SplashLengthTests: XCTestCase {
    /// Rows that sound alike only with themselves.
    private func features(_ seconds: Double) -> SkipDetector.Features {
        let n = Int(seconds / SkipDetector.frameStep), d = SkipDetector.dims
        var rng = SystemRandomNumberGenerator()
        var data = [Float](repeating: 0, count: n * d)
        for r in 0..<n {
            var row = (0..<d).map { _ in Float.random(in: -1...1, using: &rng) }
            let norm = sqrt(row.reduce(0) { $0 + $1 * $1 })
            row = row.map { $0 / norm }
            data.replaceSubrange(r * d..<(r + 1) * d, with: row)
        }
        return SkipDetector.Features(start: -SkipDetector.frameStep, fileLength: 1430, count: n, data: data)
    }

    func testTwoSecondsAtTheStartAreNoSplash() {
        let head = features(60)
        let piece = head.rows(0, Int(3 / SkipDetector.frameStep))
        let found = SkipDetector.matchPatterns([.init(kind: .intro, features: piece)], in: head)
        XCTAssertTrue(found.isEmpty, "3 s alike is not a splash: \(found)")
    }

    func testARealSplashIsStillFound() {
        let head = features(60)
        let piece = head.rows(0, Int(7 / SkipDetector.frameStep))
        let found = SkipDetector.matchPatterns([.init(kind: .intro, features: piece)], in: head)
        XCTAssertEqual(found.first?.kind, .intro)
        XCTAssertEqual(found.first?.to ?? 0, 7, accuracy: 0.5)
    }
}
