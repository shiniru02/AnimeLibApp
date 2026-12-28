import XCTest
@testable import AnimeLib

/// Kodik's marks of the very dub that plays are only hints too: taken when
/// this file's sound confirms them, else the sound's own search stands.
final class KodikOwnMarksTests: XCTestCase {
    private var keep: ((URLRequest) async throws -> (Data, URLResponse))!

    override func setUp() {
        keep = OpenSkips.network
        OpenSkips.network = { req in
            guard req.url?.host == "kodik-own.test" else { throw URLError(.notConnectedToInternet) }
            let page = #"<script>parseSkipButton("0:30-2:00,20:00-21:30", "x")</script>"#
            return (Data(page.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    override func tearDown() { OpenSkips.network = keep }

    func testOwnDubsKodikMarksAreHints() async throws {
        let dub = try XCTUnwrap(Translation(JSON.parse(Data(
            #"{"id":5,"player":"Kodik","src":"//kodik-own.test/p","views":1,"team":{"id":77,"name":"Своя"},"translation_type":{"id":2}}"#.utf8))))
        let id = 920_000_000 + Int.random(in: 0..<9_000_000)
        let ep = try XCTUnwrap(Episode(JSON.parse(Data(#"{"id":\#(id),"number":"1","item_number":1}"#.utf8)), index: 0))
        let anime = Anime(slug: "test-kodik-own-\(UUID().uuidString)", title: "T", cover: nil)
        let found = await OpenSkips.shared.segments(anime: anime, episode: ep, target: dub, kodikCandidates: [dub], duration: 1430)
        XCTAssertEqual(found.count, 2, "the page's opening and ending")
        XCTAssertTrue(found.allSatisfy(\.isHint), "not taken as they are: \(found)")
        XCTAssertTrue(PlayerModel.ownMarks(found).isEmpty)
    }

    /// Confirmed by the sound: taken, moved to where the sound heard them.
    /// Not confirmed: left out.
    func testTakenOnlyWhenTheSoundConfirms() {
        let kodik = [SkipSegment(kind: .opening, from: 30, to: 120, hint: true, source: "Kodik · Своя"),
                     SkipSegment(kind: .ending, from: 1200, to: 1290, hint: true, source: "Kodik · Своя")]
        let heard = [SkipSegment(kind: .opening, from: 33, to: 123, source: "звук")]
        let taken = PlayerModel.verified(kodik, by: heard, length: 1430)
        XCTAssertEqual(taken.count, 2)
        XCTAssertEqual(taken.first { $0.kind == .ending }?.from ?? 0, 1203, accuracy: 0.5)
        XCTAssertFalse(taken.contains(where: \.isHint))
        let off = [SkipSegment(kind: .opening, from: 60, to: 150, source: "звук")]
        XCTAssertTrue(PlayerModel.verified(kodik, by: off, length: 1430).isEmpty)
    }
}
