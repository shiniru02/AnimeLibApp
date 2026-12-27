import XCTest
@testable import AnimeLib

/// The unit tests run inside the real app: what they watched stayed in its
/// history, and «Т» showed in «Продолжить просмотр» (2.59.3). The app's
/// spots are kept before the first test and put back after the last one.
@objc(AnimeLibTestCleanup)
final class TestCleanup: NSObject, XCTestObservation {
    private var kept: Store.TestSnapshot?

    override init() {
        super.init()
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleWillStart(_ testBundle: Bundle) {
        MainActor.assumeIsolated { kept = Store.shared.snapshotForTests() }
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        MainActor.assumeIsolated {
            guard let kept else { return }
            Store.shared.putBackForTests(kept)
        }
    }
}
