import XCTest
@testable import AnimeLib

final class SharedCoversTests: XCTestCase {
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
