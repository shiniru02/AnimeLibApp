import XCTest
@testable import AnimeLib

final class AppUpdateTests: XCTestCase {
    func testNewerIsByNumbers() {
        XCTAssertTrue(AppUpdate.isNewer("2.59", than: "2.58"))
        XCTAssertTrue(AppUpdate.isNewer("2.60", than: "2.9"))
        XCTAssertTrue(AppUpdate.isNewer("2.59", than: "2.58.3"))
        XCTAssertFalse(AppUpdate.isNewer("2.58", than: "2.58"))
        // A test build is ahead of the release it was made from.
        XCTAssertFalse(AppUpdate.isNewer("2.58", than: "2.58.1"))
    }

    func testReleaseFromGitHub() throws {
        let j = try JSON.parse(Data(#"""
        {"tag_name": "v2.58", "assets": [{"name": "notes.txt", "browser_download_url": "https://example.com/a", "size": 1},
         {"name": "AnimeLib.ipa", "browser_download_url": "https://example.com/AnimeLib.ipa", "size": 7, "digest": "sha256:ab"}]}
        """#.utf8))
        let r = try XCTUnwrap(AppUpdate.Release(j))
        XCTAssertEqual(r.version, "2.58")
        XCTAssertEqual(r.url.absoluteString, "https://example.com/AnimeLib.ipa")
        XCTAssertEqual(r.size, 7)
        XCTAssertEqual(r.sha256, "ab")
        XCTAssertNil(AppUpdate.Release(try JSON.parse(Data(#"{"tag_name": "v2.58", "assets": []}"#.utf8))))
    }
}
