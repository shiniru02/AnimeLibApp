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

    /// A test build (pre-release) is offered only with «Получать бета-обновления» on.
    func testBetaOnlyWhenAsked() throws {
        let list = try JSON.parse(Data(#"""
        [{"tag_name": "v2.59.9", "prerelease": true,
          "assets": [{"name": "AnimeLib.ipa", "browser_download_url": "https://example.com/b.ipa", "size": 5}]},
         {"tag_name": "v2.60.1", "draft": true,
          "assets": [{"name": "AnimeLib.ipa", "browser_download_url": "https://example.com/d.ipa", "size": 5}]},
         {"tag_name": "v2.59", "prerelease": false,
          "assets": [{"name": "AnimeLib.ipa", "browser_download_url": "https://example.com/r.ipa", "size": 5}]},
         {"tag_name": "v2.59.10", "prerelease": true, "assets": []}]
        """#.utf8)).array
        let beta = try XCTUnwrap(AppUpdate.newest(list, beta: true))
        XCTAssertEqual(beta.version, "2.59.9", "the newest test build with a file, drafts left out")
        XCTAssertTrue(beta.beta)
        let plain = try XCTUnwrap(AppUpdate.newest(list, beta: false))
        XCTAssertEqual(plain.version, "2.59")
        XCTAssertFalse(plain.beta)
        // A release newer than the test builds wins with them on too.
        let withRelease = list + [try JSON.parse(Data(#"""
        {"tag_name": "v2.60", "assets": [{"name": "AnimeLib.ipa", "browser_download_url": "https://example.com/n.ipa", "size": 5}]}
        """#.utf8))]
        XCTAssertEqual(AppUpdate.newest(withRelease, beta: true)?.version, "2.60")
        XCTAssertTrue(AppUpdate.isNewer("2.59.10", than: "2.59.9"))
    }
}
