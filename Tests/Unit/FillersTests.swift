import XCTest
@testable import AnimeLib

final class FillersTests: XCTestCase {
    func testFillerRowsOnly() {
        let html = """
        <tr class="manga_canon odd" id="eps-53"><td class="Number">53</td><td class="Title">a</td></tr>
        <tr class="filler even" id="eps-54"><td class="Number">54</td><td class="Title">b</td></tr>
        <tr class="mixed_canon/filler odd" id="eps-55"><td class="Number">55</td></tr>
        <tr class="filler odd" id="eps-131"><td class="Number">131</td></tr>
        """
        XCTAssertEqual(Fillers.fillers(in: html), [54, 131])
    }

    func testShowNamesAndWrongEntries() {
        let html = """
        <a href="/shows/one-pace">One Pace (One Piece)</a>
        <a href="/shows/one-piece">One Piece</a>
        <a href="/shows/certain-magical-index">A Certain Magical Index (Toaru Majutsu No Index)</a>
        <a href="/shows/naruto-movie-ninja-clash-land-snow">Sailor Moon Films</a>
        <a href="/shows/naruto-shippuden">Naruto Shippuden</a>
        """
        let shows = Fillers.shows(in: html)
        XCTAssertEqual(shows[Fillers.norm("One Piece")], "one-piece")
        XCTAssertEqual(shows[Fillers.norm("Toaru Majutsu no Index")], "certain-magical-index")
        XCTAssertEqual(shows[Fillers.norm("Naruto: Shippuden")], "naruto-shippuden")
        XCTAssertNil(shows[Fillers.norm("Sailor Moon Films")], "a name that isn't the show's is left out")
    }
}
