import XCTest
@testable import AnimeLib

/// A damaged file's index is refused, it doesn't close the app.
final class DamagedFileTests: XCTestCase {
    func testHugeBoxSize() {
        let box: [UInt8] = [0, 0, 0, 1] + Array("trak".utf8) + Array(repeating: 0xFF, count: 8) + Array(repeating: 0, count: 16)
        XCTAssertEqual(Mp4Audio.children(box, 0, box.count).count, 0)
    }
}
