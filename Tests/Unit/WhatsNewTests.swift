import XCTest
@testable import AnimeLib

/// «Что нового» after an update: the points of the release's notes, without
/// the line about installing (2.60.2).
final class WhatsNewTests: XCTestCase {
    func testPointsOfTheNotes() {
        let body = """
        Что нового:
        - Эндинг можно пропускать до конца серии.
        - Окно «Что нового» после обновления.

        Установка: AnimeLib.ipa через AltStore, SideStore или Sideloadly, iOS 18 и новее.
        """
        XCTAssertEqual(WhatsNew.lines(body), ["Эндинг можно пропускать до конца серии.", "Окно «Что нового» после обновления."])
    }

    func testNoPoints() {
        XCTAssertEqual(WhatsNew.lines("Неподписанный .ipa"), [])
    }

    func testVersionOrder() {
        XCTAssertTrue(AppUpdate.isNewer("2.60.2", than: "2.60"))
        XCTAssertFalse(AppUpdate.isNewer("2.60", than: "2.60"))
    }
}
