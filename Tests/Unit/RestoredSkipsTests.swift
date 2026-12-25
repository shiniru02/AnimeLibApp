import XCTest
@testable import AnimeLib

/// Skips from a restored copy stay after the search saves its next find.
@MainActor
final class RestoredSkipsTests: XCTestCase {
    func testRestoredSkipsOutliveTheNextFind() async {
        let mark = [SkipSegment(kind: .opening, from: 10, to: 100)]
        let old = "a\(SkipDetector.algorithm):test-\(UUID().uuidString)", new = "a\(SkipDetector.algorithm):test-\(UUID().uuidString)"
        // The search is running already, with what it had.
        await SkipDetector.shared.take([:])
        await BackupManager.takeFound(skips: [old: mark], malIds: [:])
        await SkipDetector.shared.take([new: mark])
        let kept: [String: [SkipSegment]] = SkipDetector.loadJSON("skips.json") ?? [:]
        XCTAssertNotNil(kept[new])
        XCTAssertNotNil(kept[old])
    }
}
