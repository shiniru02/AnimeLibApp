import XCTest
@testable import AnimeLib

/// The bases asked about a title's skips while the connection broke off (or
/// the start didn't wait for them): asked again next time, not taken for
/// «nothing there» until the app is started anew.
final class SkipLookupRetryTests: XCTestCase {
    private var keep: ((URLRequest) async throws -> (Data, URLResponse))!

    override func setUp() async throws { keep = OpenSkips.network }
    override func tearDown() async throws { OpenSkips.network = keep }

    func testBrokenLookupIsAskedAgain() async throws {
        let anime = Anime(slug: "1--test-\(UUID().uuidString.lowercased())-anime", title: "Тест", cover: nil)
        let e = try XCTUnwrap(Episode(try JSON.parse(Data(#"{"id":970000001,"number":"1","item_number":1}"#.utf8)), index: 0))
        OpenSkips.network = { _ in throw URLError(.cancelled) }
        let first = await OpenSkips.shared.segments(anime: anime, episode: e)
        XCTAssertEqual(first, [])
        // Only Anime-Skip knows it.
        OpenSkips.network = { req in
            let url = req.url!
            guard url.host == "api.anime-skip.com" else {
                return (Data("{}".utf8), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            let asksShows = String(decoding: req.httpBody ?? Data(), as: UTF8.self).contains("searchShows")
            let body = asksShows ? #"{"data":{"searchShows":[{"id":"x","name":"t"}]}}"#
                : #"{"data":{"findEpisodesByShowId":[{"number":"1","timestamps":[{"at":10,"type":{"name":"Intro"}},{"at":100,"type":{"name":"Canon"}}]}]}}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let second = await OpenSkips.shared.segments(anime: anime, episode: e)
        XCTAssertEqual(second.map(\.kind), [.opening])
        XCTAssertEqual(second.first?.from, 10)
    }
}
