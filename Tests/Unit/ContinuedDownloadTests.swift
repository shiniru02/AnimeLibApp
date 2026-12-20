import XCTest
@testable import AnimeLib

/// The name of the iPad's background download task.
@MainActor
final class ContinuedDownloadTests: XCTestCase {
    func testName() {
        XCTAssertEqual(ContinuedDownload.name(in: ["a.b.downloads.*"], run: "1"), "a.b.downloads.1")
        XCTAssertNil(ContinuedDownload.name(in: [], run: "1"), "nothing permitted, nothing asked for")
    }

    /// Info.plist has it, begun with the app's own id as iPadOS demands.
    func testPermittedInInfo() throws {
        let list = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        let name = try XCTUnwrap(ContinuedDownload.name(in: list, run: "1"))
        XCTAssertEqual(name, try XCTUnwrap(Bundle.main.bundleIdentifier) + ".downloads.1")
    }
}
