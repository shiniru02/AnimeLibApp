import XCTest
@testable import AnimeLib

/// The name of the iPad's background download task.
@MainActor
final class ContinuedDownloadTests: XCTestCase {
    func testName() {
        XCTAssertEqual(ContinuedDownload.name(in: ["a.b.downloads.*"], app: "a.b", run: "1"), "a.b.downloads.1")
        XCTAssertNil(ContinuedDownload.name(in: ["a.b.downloads.*"], app: "c.d", run: "1"), "signed under another id: iOS would refuse it")
    }

    /// Info.plist has it, begun with the app's own id as iPadOS demands.
    func testPermittedInInfo() throws {
        let list = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        let app = try XCTUnwrap(Bundle.main.bundleIdentifier)
        XCTAssertEqual(ContinuedDownload.name(in: list, app: app, run: "1"), app + ".downloads.1")
    }
}
