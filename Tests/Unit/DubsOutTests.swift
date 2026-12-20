import XCTest
@testable import AnimeLib

/// «★ AniDUB» on an episode's row.
@MainActor
final class DubsOutTests: XCTestCase {
    private func dub(_ team: Int, player: String = "Kodik", src: String = "//kodik/1") throws -> Translation {
        try XCTUnwrap(Translation(JSON.parse(Data(#"{"id":1,"player":"\#(player)","src":"\#(src)","team":{"id":\#(team),"name":"T"}}"#.utf8))))
    }

    func testOutIsKeptBetweenLaunchesAndNotYetIsNot() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let dubs = DubsOut(file: file)
        XCTAssertTrue(dubs.take([try dub(5), try dub(7)], episode: 11, team: 7))
        XCTAssertFalse(dubs.take([try dub(5)], episode: 12, team: 7))
        XCTAssertFalse(dubs.take([try dub(7, player: "Other")], episode: 13, team: 7), "nothing the app can play")

        let next = DubsOut(file: file)
        XCTAssertTrue(next.known(11, team: 7))
        XCTAssertFalse(next.known(12, team: 7))
        XCTAssertFalse(next.known(11, team: 5), "another dub starred")
    }
}
