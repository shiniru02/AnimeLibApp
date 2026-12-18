import XCTest

/// The main ways through the app, on saved API answers (App/Fixtures):
/// the app is started with -UITestFixtures and sends nothing to the site.
final class AnimeLibUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
    }

    // MARK: Tests

    func testOpenTitleAndBack() throws {
        try openTitle()
        tapBack()
        XCTAssertTrue(waitGone(titleMenu), "the title page closed")
        XCTAssertTrue(firstCell.waitForExistence(timeout: 5), "back in the feed")
        XCTAssertTrue(app.buttons["tab.feed"].exists, "the tab bar is there")
    }

    func testCancelledBackSwipeKeepsButtons() throws {
        try openTitle()
        // A slow swipe from the left edge to about a third, let go: the page stays.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("cancel-swipe")
        XCTAssertTrue(onTitlePage, "the swipe was let go early, the title page must still be open")
        checkButtonsAfterCancel("back swipe")
    }

    func testCancelledZoomDismissKeepsButtons() throws {
        try openTitle()
        // Pull the page down from the middle by a quarter of the screen, let go.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("cancel-zoom")
        XCTAssertTrue(onTitlePage, "the pull was let go early, the title page must still be open")
        checkButtonsAfterCancel("zoom dismiss")
    }

    func testOpenEpisodeShowsPlayer() throws {
        try openPlayer()
        attachScreenshot("player")
    }

    func testCollapseToMiniAndBack() throws {
        try openPlayer()
        // Swipe the video down: the player shrinks into the small window.
        let video = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let down = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        video.press(forDuration: 0.05, thenDragTo: down, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(playerScreen), "the big player went away")
        let mini = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5), "the small window is there")
        attachScreenshot("mini")
        mini.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 5), "the player opened again")
    }

    // MARK: Steps

    private var firstCell: XCUIElement { app.buttons.matching(identifier: "anime.cell").firstMatch }
    private var titleMenu: XCUIElement { app.buttons["title.menu"] }
    private var playerScreen: XCUIElement { app.descendants(matching: .any)["player.screen"] }
    private var onTitlePage: Bool { app.buttons.matching(identifier: "episode.row").firstMatch.exists }

    /// The system back button of the top bar.
    private var backButton: XCUIElement {
        let byId = app.navigationBars.buttons["BackButton"]
        if byId.exists { return byId }
        return app.navigationBars.buttons.matching(NSPredicate(format: "identifier != 'title.menu'")).firstMatch
    }

    private func openTitle() throws {
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
        let cells = app.buttons.matching(identifier: "anime.cell")
        let cell = (0..<min(cells.count, 12)).map { cells.element(boundBy: $0) }.first { $0.isHittable } ?? firstCell
        cell.tap()
        XCTAssertTrue(titleMenu.waitForExistence(timeout: 10), "the title page opened")
        XCTAssertTrue(app.buttons.matching(identifier: "episode.row").firstMatch.waitForExistence(timeout: 10),
                      "the episodes came")
        // The opening animation is over.
        XCTAssertTrue(waitHittable(titleMenu), "the menu button can be pressed")
    }

    private func openPlayer() throws {
        try openTitle()
        let row = app.buttons.matching(identifier: "episode.row").firstMatch
        XCTAssertTrue(waitHittable(row), "the first episode can be pressed")
        row.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
    }

    private func tapBack() {
        let back = backButton
        XCTAssertTrue(back.waitForExistence(timeout: 5), "the back button is there")
        back.tap()
    }

    /// After a swipe let go early, both buttons on top must still work.
    /// The bug is known: fixed in stage 2, until then the test expects it.
    private func checkButtonsAfterCancel(_ what: String) {
        let back = backButton
        let backOK = back.exists && back.isHittable
        let menuOK = titleMenu.exists && titleMenu.isHittable
        // In the log, so the report can say whether the bug showed up.
        print("STAGE1 \(what): back exists=\(back.exists) hittable=\(back.exists && back.isHittable); "
              + "menu exists=\(titleMenu.exists) hittable=\(menuOK); bug reproduced=\(!(backOK && menuOK))")
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("кнопки после отменённого свайпа, чинится в этапе 2", options: options) {
            XCTAssertTrue(backOK, "\(what): the back button is there and can be pressed")
            XCTAssertTrue(menuOK, "\(what): the ⋯ button is there and can be pressed")
        }
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        element.waitForNonExistence(timeout: timeout)
    }

    private func waitHittable(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let p = NSPredicate(format: "exists == true AND hittable == true")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: element)], timeout: timeout) == .completed
    }
}
