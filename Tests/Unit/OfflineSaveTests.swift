import XCTest
@testable import AnimeLib

/// A spot saved without internet is dropped only when the site will never
/// take it; a sign-in that ran out is not that.
final class OfflineSaveTests: XCTestCase {
    func testSignInRanOutKeepsTheSpot() {
        for s in [0, 401, 403, 408, 429, 500, 503] { XCTAssertFalse(SiteSync.refusedForGood(s), "\(s)") }
        for s in [400, 404, 422] { XCTAssertTrue(SiteSync.refusedForGood(s), "\(s)") }
    }
}
