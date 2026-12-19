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
        // Pull the page down from the middle a little, stop, let go. A quarter
        // of the screen already closes the page (seen in the first run).
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("cancel-zoom")
        XCTAssertTrue(onTitlePage, "the pull was let go early, the title page must still be open")
        checkButtonsAfterCancel("zoom dismiss")
    }

    /// The site refused the episode list: that is said, not «Серий пока нет».
    func testRefusedEpisodesAreNotNoEpisodes() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestRefuseEpisodes"]
        app.launch()
        try openTitle(episodes: false)
        XCTAssertTrue(app.buttons["Повторить"].waitForExistence(timeout: 20), "the page offers to try again")
        attachScreenshot("refused-episodes")
        XCTAssertFalse(app.buttons["Серий пока нет"].exists, "nothing says the title has no episodes")
        XCTAssertFalse(app.staticTexts["Нет серий"].exists)
    }

    func testOpenEpisodeShowsPlayer() throws {
        try openPlayer()
        attachScreenshot("player")
    }

    func testCollapseToMiniAndBack() throws {
        try openPlayer()
        shrink()
        // The screen stays in the tree while small (it holds the small window),
        // so the small window's own size tells which state it is in.
        let mini = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(wait({ self.isSmall(mini) }), "the player shrank into the small window")
        attachScreenshot("mini")
        mini.tap()
        XCTAssertTrue(wait({ !self.isSmall(mini) }), "the player opened again")
        XCTAssertTrue(playerScreen.exists, "the player screen is shown")
    }

    /// The button on AirPods: the system's own play/pause command, sent the
    /// way a headset sends it, reaches the player inside the app and behind it.
    func testHeadsetButtonPausesAndPlays() throws {
        try openPlayer()
        shrink()
        // The small window's button says what the player is doing.
        let pause = app.buttons["Пауза"].firstMatch, play = app.buttons["Смотреть"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 30), "the video plays")
        try pressHeadsetButton()
        XCTAssertTrue(play.waitForExistence(timeout: 5), "one press pauses")
        try pressHeadsetButton()
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "another one plays")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        try pressHeadsetButton()
        app.activate()
        XCTAssertTrue(play.waitForExistence(timeout: 5), "a press outside the app pauses too")
        attachScreenshot("headset")
    }

    /// What iOS itself calls when a headset's button is pressed.
    private func pressHeadsetButton() throws {
        typealias Send = @convention(c) (Int, NSDictionary?) -> Bool
        let lib = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)
        let f = try XCTUnwrap(dlsym(lib, "MRMediaRemoteSendCommand"), "no system command in this iOS")
        XCTAssertTrue(unsafeBitCast(f, to: Send.self)(2, nil), "the system took the command")
    }

    /// Closing the player and opening another episode at once: the second
    /// screen must come up, not be swept away by the end of the closing.
    func testReopenRightAfterClose() throws {
        try openPlayer()
        shrink()
        let mini = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(wait({ self.isSmall(mini) }), "the player shrank into the small window")
        let first = mini.label
        // Both spots are found first, so nothing comes between the two taps.
        let rows = app.buttons.matching(identifier: "episode.row")
        XCTAssertTrue(waitHittable(rows.element(boundBy: 1)), "another episode can be pressed")
        let another = spot(rows.element(boundBy: 1))
        // The small window is one button for the test, so its X is found by place.
        let window = mini.frame
        let cross = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: window.maxX - 22, dy: window.minY + 22))
        cross.tap()
        another.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
        // Longer than the closing and its safety net (0.9 s) together.
        Thread.sleep(forTimeInterval: 2)
        attachScreenshot("reopened")
        XCTAssertTrue(playerScreen.exists, "the player screen stayed")
        XCTAssertFalse(isSmall(mini), "it is open, not small")
        XCTAssertNotEqual(mini.label, first, "it is the other episode")
    }

    private func spot(_ e: XCUIElement) -> XCUICoordinate {
        let f = e.frame
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY))
    }

    /// Swipes the video down: the player shrinks into the small window.
    private func shrink() {
        let video = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let down = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        video.press(forDuration: 0.05, thenDragTo: down, withVelocity: .fast, thenHoldForDuration: 0)
    }

    /// The small window is on screen at its own size, not blown up over the video.
    private func isSmall(_ mini: XCUIElement) -> Bool {
        mini.exists && mini.frame.width > 0 && mini.frame.width < app.frame.width * 0.7
    }

    private func wait(_ check: @escaping () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check() }, object: nil)
        return XCTWaiter().wait(for: [done], timeout: timeout) == .completed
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

    private func openTitle(episodes: Bool = true) throws {
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
        let cells = app.buttons.matching(identifier: "anime.cell")
        let cell = (0..<min(cells.count, 12)).map { cells.element(boundBy: $0) }.first { $0.isHittable } ?? firstCell
        cell.tap()
        XCTAssertTrue(titleMenu.waitForExistence(timeout: 10), "the title page opened")
        if episodes {
            XCTAssertTrue(app.buttons.matching(identifier: "episode.row").firstMatch.waitForExistence(timeout: 10),
                          "the episodes came")
        }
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
    private func checkButtonsAfterCancel(_ what: String) {
        XCTAssertTrue(waitHittable(backButton), "\(what): the back button is there and can be pressed")
        XCTAssertTrue(waitHittable(titleMenu), "\(what): the ⋯ button is there and can be pressed")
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
