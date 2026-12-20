import XCTest
@testable import AnimeLib

final class SharedCoversTests: XCTestCase {
    /// The cover inside the activity: a JPEG that fits, read back in full.
    func testInlineCover() throws {
        let size = CGSize(width: 250, height: 350)
        let image = UIGraphicsImageRenderer(size: size).image { c in
            for y in stride(from: 0, to: 350, by: 7) {
                for x in stride(from: 0, to: 250, by: 7) {
                    UIColor(hue: CGFloat((x * 31 + y * 17) % 100) / 100, saturation: 1, brightness: 1, alpha: 1).setFill()
                    c.fill(CGRect(x: x, y: y, width: 7, height: 7))
                }
            }
        }
        let data = try XCTUnwrap(LiveDownloads.tiny(image), "even a busy picture fits")
        XCTAssertLessThanOrEqual(data.count, LiveDownloads.tinyLimit)
        XCTAssertEqual([UInt8](data.prefix(2)), [0xFF, 0xD8], "a JPEG")
        XCTAssertNotNil(SharedCovers.picture(data))
        XCTAssertNil(SharedCovers.picture(Data([1, 2, 3])), "no picture, not an empty one")
    }

    /// The island's cover is never bigger than its place, whatever came in.
    func testFittedIsTheSizeOfItsPlace() {
        for source in [CGSize(width: 250, height: 350), CGSize(width: 400, height: 100), CGSize(width: 20, height: 30)] {
            let image = UIGraphicsImageRenderer(size: source).image { $0.fill(CGRect(origin: .zero, size: source)) }
            let small = SharedCovers.fitted(image, to: CGSize(width: 18, height: 24))
            XCTAssertEqual(small.size, CGSize(width: 18, height: 24))
            XCTAssertEqual(small.cgImage?.width, 54)
            XCTAssertEqual(small.cgImage?.height, 72)
        }
    }
}
