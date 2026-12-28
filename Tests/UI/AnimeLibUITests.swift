import XCTest

/// The main ways through the app, on saved API answers (App/Fixtures):
/// the app is started with -UITestFixtures and sends nothing to the site.
final class AnimeLibUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-UITestFixtures", "-UITestFromStart"]
        app.launch()
        // Launched again within a test, the app keeps its spot.
        app.launchArguments = ["-UITestFixtures"]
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
        // The same share of a wide iPad is far enough to close the page.
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: pad ? 0.15 : 0.35, dy: 0.5))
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

    /// An account of the tests' own: one title in «Запланировано», none in «Смотрю».
    private func launchWithLists(open folder: String) {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestLists", "-libraryFolder", folder, "-listHidden", "()", "-listOrder", "()"]
        app.launch()
    }

    private func list(_ name: String, _ count: Int) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", "\(name), \(count)")).firstMatch
    }

    /// «Все» in the library: the site refused it, asked without a list.
    func testAllListsOpenAtOnce() throws {
        launchWithLists(open: "22")
        app.buttons["tab.library"].tap()
        XCTAssertTrue(waitHittable(list("Все", 1), timeout: 10), "the lists came")
        list("Все", 1).tap()
        XCTAssertTrue(wait({ self.app.staticTexts["Не загрузилось"].exists || self.libraryTitles == 1 }))
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("library-all")
        XCTAssertFalse(app.staticTexts["Не загрузилось"].exists, "«Все» is not refused")
        XCTAssertEqual(libraryTitles, 1, "the titles of every list are there")
    }

    /// A title put in a list from its page: the library, opened earlier,
    /// counts it and shows it.
    func testLibraryCountsATitlePutInAList() throws {
        launchWithLists(open: "21")
        app.buttons["tab.library"].tap()
        XCTAssertTrue(waitHittable(list("Смотрю", 0), timeout: 10), "nothing in «Смотрю» yet")
        app.buttons["tab.feed"].tap()
        try openTitle(named: "Чёрный клевер 2")
        let button = app.buttons.matching(NSPredicate(format: "label CONTAINS 'В список'")).firstMatch
        XCTAssertTrue(waitHittable(button), "the title is in no list")
        button.tap()
        let watching = app.buttons["Смотрю"]
        XCTAssertTrue(waitHittable(watching), "the menu of lists is open")
        watching.tap()
        XCTAssertTrue(waitGone(button), "the title is in «Смотрю»")
        app.buttons["tab.library"].tap()
        let counted = wait({ self.list("Смотрю", 1).exists && self.list("Все", 2).exists })
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("library-counts")
        XCTAssertTrue(counted, "«Смотрю 1» and «Все 2»")
        XCTAssertEqual(libraryTitles, 1, "the title is in the list on screen")
    }

    private var siteNote: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'не ответил'")).firstMatch
    }

    /// The site is silent: the library and a title page show what they
    /// showed last time and say nothing about it.
    func testPagesOpenFromThePhone() throws {
        launchWithLists(open: "22")
        app.buttons["tab.library"].tap()
        XCTAssertTrue(wait({ self.libraryTitles == 1 }, timeout: 10), "the list came")
        app.buttons.matching(identifier: "anime.cell").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertTrue(app.buttons["episode.row"].firstMatch.waitForExistence(timeout: 10), "the episodes came")
        attachScreenshot("page-new")

        app.terminate()
        app.launchArguments += ["-UITestSilent", "600", "-UITestKept"]
        app.launch()
        app.buttons["tab.library"].tap()
        XCTAssertTrue(wait({ self.libraryTitles == 1 }, timeout: 10), "last time's list")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(siteNote.exists, "nothing about the site")
        attachScreenshot("library-old")
        app.buttons.matching(identifier: "anime.cell").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertTrue(app.buttons["episode.row"].firstMatch.waitForExistence(timeout: 10), "last time's episodes")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(siteNote.exists, "nothing about the site")
        attachScreenshot("page-old")
    }

    /// Opened once so the feed is kept, then again with the site silent.
    private func launchSilent() {
        launchWithLists(open: "22")
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed is kept")
        Thread.sleep(forTimeInterval: 3)
        app.terminate()
        app.launchArguments += ["-UITestSilent", "18"]
        app.launch()
    }

    /// Once the site answers again, the library fills by itself.
    func testLibraryRenewsWhenTheSiteAnswers() throws {
        launchSilent()
        app.buttons["tab.library"].tap()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(list("Запланировано", 1).exists, "the site is silent")
        XCTAssertTrue(list("Запланировано", 1).waitForExistence(timeout: 30), "the lists came by themselves")
        XCTAssertTrue(wait({ self.libraryTitles == 1 }, timeout: 10), "and the titles")
    }

    /// The same for a title's page.
    func testTitleRenewsWhenTheSiteAnswers() throws {
        launchSilent()
        XCTAssertTrue(waitHittable(firstCell, timeout: 10))
        firstCell.tap()
        XCTAssertTrue(titleMenu.waitForExistence(timeout: 10), "the title page opened")
        let row = app.buttons["episode.row"].firstMatch
        XCTAssertFalse(row.exists, "the site is silent")
        XCTAssertTrue(row.waitForExistence(timeout: 30), "the episodes came by themselves")
    }

    /// Covers in the library on screen (the other tabs lie under it).
    private var libraryTitles: Int {
        app.buttons.matching(identifier: "anime.cell").allElementsBoundByIndex.filter(\.isHittable).count
    }

    /// «Скачать обновление» opens «Поделиться» by itself; saved to Files, the
    /// app is back on the same page.
    func testUpdateIsDownloadedAndShared() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestUpdate", "99.0"]
        app.launch()
        app.buttons["tab.settings"].tap()
        let update = app.buttons["settings.update"]
        // To the end: the row clears the tab bar there.
        let last = app.buttons["settings.skipReports"]
        for _ in 0..<8 where !last.isHittable { app.swipeUp() }
        app.swipeUp()
        XCTAssertTrue(waitHittable(update), "the update is in «О программе»")
        XCTAssertEqual(update.label, "Скачать обновление 99.0")
        attachScreenshot("update-row")
        update.tap()
        saveToFiles("update")
        XCTAssertTrue(waitHittable(update, timeout: 10), "back in the settings")
        attachScreenshot("update-after")
    }

    /// «Получать бета-обновления» is at the end of «О программе», off at first.
    func testBetaUpdatesSwitch() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestUpdate", "2.0"]
        app.launch()
        app.buttons["tab.settings"].tap()
        let beta = app.switches["settings.betaUpdates"]
        for _ in 0..<8 where !beta.isHittable { app.swipeUp() }
        app.swipeUp()
        XCTAssertTrue(waitHittable(beta), "the switch is in «О программе»")
        XCTAssertEqual(beta.value as? String, "0", "off by default")
        attachScreenshot("beta-off")
        beta.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(wait({ (beta.value as? String) == "1" }, timeout: 5), "turns on")
        attachScreenshot("beta-on")
        beta.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(wait({ (beta.value as? String) == "0" }, timeout: 5), "and off")
    }

    /// The latest version is installed: «О программе» has nothing to download.
    func testNoDownloadWhenLatestIsInstalled() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestUpdate", "2.0"]
        app.launch()
        app.buttons["tab.settings"].tap()
        let last = app.buttons["settings.skipReports"]
        for _ in 0..<8 where !last.isHittable { app.swipeUp() }
        app.swipeUp()
        XCTAssertTrue(waitHittable(last), "«О программе» is on screen")
        XCTAssertTrue(app.staticTexts["Версия"].exists)
        XCTAssertFalse(app.buttons["settings.update"].exists, "no «Скачать AnimeLib» for the version installed")
        attachScreenshot("about-latest")
    }

    /// A newer version is offered on every tab, clear of its title and the
    /// library's lists; closed, it is gone from all of them.
    func testUpdateCardIsClearOfTheTitles() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestLists", "-UITestUpdate", "99.0", "-updateClosed", "0"]
        app.launch()
        // The other tabs stay alive under this one, each with its own card.
        func shown(_ id: String) -> XCUIElement? {
            app.buttons.matching(identifier: id).allElementsBoundByIndex.first { $0.isHittable }
        }
        for (tab, title) in [("feed", "Лента"), ("library", "Библиотека"), ("downloads", "Скачанное"),
                             ("settings", "Настройки"), ("catalog", "Поиск")] {
            app.buttons["tab.\(tab)"].firstMatch.tap()
            XCTAssertTrue(wait({ shown("update.download") != nil }, timeout: 15), "\(title): the card")
            let card = try XCTUnwrap(shown("update.download"))
            let header = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
            XCTAssertTrue(header.exists, title)
            // The card is 72 high around its button.
            let top = card.frame.midY - 36
            XCTAssertGreaterThanOrEqual(top, header.frame.maxY - 1, "\(title): under the title")
            if tab == "library" {
                let list = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Все'")).firstMatch
                XCTAssertTrue(waitHittable(list), "the lists")
                XCTAssertGreaterThanOrEqual(top, list.frame.maxY, "under the lists")
            }
            Thread.sleep(forTimeInterval: 1)
            attachScreenshot("card-\(tab)")
        }
        app.buttons["Закрыть поиск"].firstMatch.tap()
        XCTAssertTrue(waitHittable(app.buttons["tab.feed"]))
        app.buttons["tab.feed"].firstMatch.tap()
        let row = app.staticTexts["Онгоинги сезона"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let place = row.frame.minY
        try XCTUnwrap(shown("update.close")).tap()
        XCTAssertTrue(wait({ shown("update.download") == nil }), "closed")
        XCTAssertEqual(row.frame.minY, place, accuracy: 1, "it lay over the page, not in it")
        attachScreenshot("card-closed")
        app.buttons["tab.library"].firstMatch.tap()
        XCTAssertNil(shown("update.download"), "and gone from the other tabs")
    }

    /// How far the file has come is seen in the card.
    func testUpdateCardShowsProgress() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestUpdate", "99.0", "-updateClosed", "0", "-UITestUpdateProgress", "0.46"]
        app.launch()
        XCTAssertTrue(app.staticTexts["46 %"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["update.download"].exists)
        attachScreenshot("card-progress")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(wait({ self.app.frame.width > self.app.frame.height }))
        XCTAssertTrue(app.staticTexts["46 %"].firstMatch.isHittable, "on its side too")
        attachScreenshot("card-landscape")
    }

    /// Copies go to Google Drive or a folder, and a folder is the app's own
    /// until another is picked; iCloud is not offered.
    func testPlacesForCopies() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-syncEnabled", "YES"]
        app.launch()
        app.buttons["tab.settings"].tap()
        app.buttons["Синхронизация"].firstMatch.tap()
        func choice(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name + ", Копии")).firstMatch
        }
        XCTAssertTrue(waitHittable(choice("Google Drive")) && choice("Папка").exists, "two places")
        XCTAssertLessThan(choice("Google Drive").frame.minY, choice("Папка").frame.minY, "Google Drive comes first")
        XCTAssertFalse(app.staticTexts["iCloud"].exists || app.buttons["iCloud"].exists)
        let own = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'На устройстве / AnimeLib'")).firstMatch
        choice("Папка").tap()
        XCTAssertTrue(own.waitForExistence(timeout: 5), "the app's own folder at once")
        XCTAssertTrue(app.buttons["Выбрать другую папку…"].exists)
        attachScreenshot("places-folder")
        choice("Google Drive").tap()
        XCTAssertTrue(waitGone(own), "back to Google Drive")
        attachScreenshot("places-drive")
    }

    /// A saved version goes to Files, and the app is back on its page.
    func testSavedVersionIsShared() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures"]
        app.launch()
        app.buttons["tab.settings"].tap()
        app.buttons["Синхронизация"].firstMatch.tap()
        let versions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Сохранённые версии'")).firstMatch
        XCTAssertTrue(waitHittable(versions))
        versions.tap()
        let now = app.buttons["Сохранить сейчас"]
        XCTAssertTrue(waitHittable(now))
        now.tap()
        let share = app.buttons["Поделиться"].firstMatch
        XCTAssertTrue(waitHittable(share), "the version is in the list")
        share.tap()
        saveToFiles("version")
        XCTAssertTrue(waitHittable(now, timeout: 10), "back on the page of versions")
        attachScreenshot("version-after")
    }

    /// «Поделиться» is open: «Сохранить в Файлах», the first place offered.
    private func saveToFiles(_ shot: String) {
        let save = app.descendants(matching: .any).matching(NSPredicate(format: "label LIKE 'Сохранить?в?Файл*' OR label == 'Save to Files'")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10), "«Поделиться» is open with «Сохранить в Файлах»")
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("\(shot)-share")
        save.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label IN {'Сохранить', 'Save'}")).firstMatch
        XCTAssertTrue(waitHittable(confirm, timeout: 15), "the place to save in can be chosen")
        // A tap while the window still slides in is lost (iPad).
        var last = CGRect.null
        XCTAssertTrue(wait({
            let now = confirm.frame
            defer { last = now }
            return now == last
        }), "the window stands still")
        attachScreenshot("\(shot)-save")
        confirm.tap()
        // The same file may be there from an earlier run.
        let replace = app.buttons.matching(NSPredicate(format: "label IN {'Заменить', 'Replace'}")).firstMatch
        if replace.waitForExistence(timeout: 2) { replace.tap() }
        XCTAssertTrue(waitGone(confirm, timeout: 10), "the window to save in closed")
    }

    /// The row of the next episode goes once that episode is out.
    func testUpcomingRowOnlyWhileItIsToCome() throws {
        for (next, shown) in [("13:24", true), ("12:-4", false), ("13:-1", false)] {
            app.terminate()
            app.launchArguments = ["-UITestFixtures", "-UITestNextEpisode", next]
            app.launch()
            try openTitle(named: "Чёрный клевер 2")
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Порядок серий'")).firstMatch.tap()
            app.buttons["С последней серии"].firstMatch.tap()
            let row = app.descendants(matching: .any)["episode.upcoming"].firstMatch
            if shown {
                XCTAssertTrue(row.waitForExistence(timeout: 10), "\(next): to come")
            } else {
                XCTAssertFalse(row.waitForExistence(timeout: 3), "\(next): nothing to wait for")
            }
            attachScreenshot("upcoming-\(next)")
        }
    }

    /// «13 эп. · завтра» on a cover in the feed: gone once its time has passed.
    func testFeedCaptionOnlyWhileItIsToCome() throws {
        for (next, shown) in [("13:24", true), ("12:-4", false)] {
            app.terminate()
            app.launchArguments = ["-UITestFixtures", "-UITestNextEpisode", next]
            app.launch()
            XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
            let number = next.split(separator: ":")[0]
            let caption = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "\(number) эп.")).firstMatch
            let came = caption.waitForExistence(timeout: shown ? 20 : 8)
            // The captions stand behind the tab bar on a phone.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            attachScreenshot("feed-\(next)")
            XCTAssertEqual(came, shown, next)
        }
    }

    /// «СКОРО» in «Смотрю»: not for a title hundreds of episodes behind.
    func testSoonOnlyForTitlesCaughtUp() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestNextEpisode", "1181:24", "-UITestWatching", "768"]
        app.launch()
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
        func cover(_ title: String, _ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, text)).firstMatch
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        XCTAssertTrue(cover("Чёрный клевер 2", "СКОРО").waitForExistence(timeout: 20), "seen to the newest: waits for the next")
        // The far behind one stands at the row's end.
        // Off screen a cover has no place to press, so places are compared.
        let screen = app.frame
        func seen(_ e: XCUIElement) -> Bool { e.exists && !e.frame.isEmpty && screen.contains(e.frame) }
        let covers = app.buttons.matching(identifier: "anime.cell")
        let onePiece = covers.matching(NSPredicate(format: "label CONTAINS 'Ван-Пис' AND (label CONTAINS 'СКОРО' OR label CONTAINS 'из 1180')")).firstMatch
        let y = cover("Чёрный клевер 2", "СКОРО").frame.midY / screen.height
        for _ in 0..<6 where !seen(onePiece) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: y))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y)))
        }
        attachScreenshot("soon")
        XCTAssertTrue(cover("Ван-Пис", "серия 768 из 1180").exists, "where it stands")
        XCTAssertFalse(cover("Ван-Пис", "СКОРО").exists)
        XCTAssertFalse(cover("Ван-Пис", "1181").exists)
    }

    /// «НОВАЯ» in «Смотрю»: the same rule, so no «413 НОВЫХ».
    func testNewOnlyForTitlesCaughtUp() throws {
        for (behind, text) in [("0", "НОВАЯ"), ("5", "серия 7 из 12")] {
            app.terminate()
            app.launchArguments = ["-UITestFixtures", "-UITestWatching", "768", "-UITestBehind", behind, "-UITestStar", "23695--tokyo-revengers-zoku-hen-anime:33065:OnWave"]
            app.launch()
            XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            let covers = app.buttons.matching(identifier: "anime.cell").matching(NSPredicate(format: "label CONTAINS 'Токийские мстители'"))
            let came = covers.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 20)
            attachScreenshot("new-\(behind)")
            XCTAssertTrue(came, "\(behind) behind: \(text)")
            XCTAssertEqual(covers.matching(NSPredicate(format: "label CONTAINS 'НОВ'")).count > 0, behind == "0")
        }
    }

    /// Each episode's row says whether it is out in the starred dub.
    func testStarredDubOnRows() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestStar", "23695--tokyo-revengers-zoku-hen-anime:32416:AniDUB"]
        app.launch()
        try openTitle(named: "Токийские мстители")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Порядок серий'")).firstMatch.tap()
        app.buttons["С последней серии"].firstMatch.tap()
        func row(_ n: Int, _ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier == 'episode.row' AND label CONTAINS %@ AND label CONTAINS %@",
                                             "Серия \(n)", text)).firstMatch
        }
        XCTAssertTrue(row(12, "Нет в озвучке AniDUB").waitForExistence(timeout: 10))
        XCTAssertTrue(row(11, "Вышла в озвучке AniDUB").waitForExistence(timeout: 10))
        // The site doesn't answer about the 10th: nothing is claimed.
        XCTAssertFalse(row(10, "AniDUB").exists)
        attachScreenshot("dub")
    }

    /// The star is that title's own: a title without one marks nothing.
    func testStarIsTitlesOwn() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestStar", "23695--tokyo-revengers-zoku-hen-anime:32416:AniDUB"]
        app.launch()
        try openTitle(named: "Чёрный клевер 2")
        let marked = app.buttons.matching(NSPredicate(format: "identifier == 'episode.row' AND label CONTAINS 'в озвучке'"))
        XCTAssertFalse(marked.firstMatch.waitForExistence(timeout: 5), "no star here: no favourite dub")
        attachScreenshot("no-star")
        backButton.tap()
        try openTitle(named: "Токийские мстители")
        XCTAssertTrue(marked.firstMatch.waitForExistence(timeout: 10), "its own star marks the rows")
        attachScreenshot("own-star")
    }

    /// The settings in their groups: accounts and sync first, the app's
    /// own details last; each account is a page of its own.
    func testSettingsGroups() throws {
        app.buttons["Настройки"].firstMatch.tap()
        let accounts = app.staticTexts["Аккаунты и синхронизация"].firstMatch
        XCTAssertTrue(accounts.waitForExistence(timeout: 10), "accounts and sync come first")
        for name in ["Просмотр", "Пропуски"] {
            XCTAssertTrue(app.staticTexts[name].firstMatch.exists, "the group «\(name)» is there")
        }
        attachScreenshot("settings")
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["О программе"].firstMatch.waitForExistence(timeout: 5), "the app's own details last")
        app.swipeDown()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'AnimeLib'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["AnimeLib"].waitForExistence(timeout: 10), "the account page opens")
        attachScreenshot("settings-animelib")
    }

    /// In the «Скачанное» tab, under the downloads: what is in the cache,
    /// and the bar right under the episode coming in (2.57.6).
    func testDownloadsShowCacheWithItsBar() throws {
        openDownloads(["-UITestSaved", "YES", "-UITestCache", "YES"])
        // Beside the cache the fixtures download episodes 3 and 4.
        let downloads = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'download.'"))
        XCTAssertTrue(waitHittable(downloads.firstMatch), "the downloads are there")
        let header = app.staticTexts["В кэше"].firstMatch
        for _ in 0..<6 where !header.isHittable { app.swipeUp() }
        XCTAssertTrue(header.exists, "the cache group is there")
        let last = downloads.element(boundBy: downloads.count - 1)
        if last.exists {
            XCTAssertGreaterThan(header.frame.minY, last.frame.maxY, "under the downloads")
        }
        let done = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
        let coming = app.staticTexts["Серия 2 · AniLibria · 1080p · качается 42%"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "the finished episode with its size")
        XCTAssertTrue(coming.exists, "the episode coming in, with its share")
        XCTAssertTrue(app.staticTexts["Чёрный клевер 2"].firstMatch.exists, "under its title")
        let bars = app.progressIndicators.matching(identifier: "cache.progress")
        XCTAssertEqual(bars.count, 1, "one bar: a finished episode has none")
        let bar = bars.firstMatch
        XCTAssertGreaterThan(bar.frame.minY, coming.frame.maxY - 1, "right under its episode")
        XCTAssertLessThan(bar.frame.minY - coming.frame.maxY, 20, "close to it")
        XCTAssertGreaterThan(bar.frame.width, coming.frame.width * 0.8, "across the row")
        let picture = app.otherElements.matching(identifier: "cache.picture").firstMatch
        XCTAssertTrue(picture.exists, "with a picture, as the saved ones")
        XCTAssertLessThan(picture.frame.maxX, done.frame.minX + 1, "before the text")
        showInTheMiddle(header)
        attachScreenshot("downloads-cache")
        // On its side: the iPad here. (A phone on its side takes no list
        // scrolling from the test runner; it was checked by hand.)
        guard app.windows.firstMatch.frame.width > 700 else { return }
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        XCTAssertTrue(wait({ window.frame.width > window.frame.height }), "the screen turned")
        for _ in 0..<8 where !header.exists { app.swipeDown() }
        for _ in 0..<10 where !(coming.exists && bar.exists) { app.swipeUp() }
        XCTAssertTrue(coming.exists && bar.exists, "and on its side too")
        showInTheMiddle(header)
        XCTAssertGreaterThan(bar.frame.minY, coming.frame.maxY - 1, "still under its episode")
        attachScreenshot("downloads-cache-landscape")
    }

    /// Scrolls a little at a time until the element is in the upper middle.
    private func showInTheMiddle(_ e: XCUIElement) {
        let h = app.windows.firstMatch.frame.height
        for _ in 0..<12 where e.frame.minY > h * 0.45 || e.frame.minY < h * 0.15 {
            let up = e.frame.minY > h * 0.45
            let from = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.7 : 0.4))
            from.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(
                withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.45 : 0.65)))
        }
    }

    /// A cached episode plays from «Скачанное» with a tap; it does not
    /// become a download. With nothing downloaded the cache is still shown.
    func testCachedEpisodePlaysFromDownloads() throws {
        openDownloads(["-UITestCache", "YES"])
        let header = app.staticTexts["В кэше"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the cache, with nothing downloaded")
        XCTAssertFalse(app.staticTexts["Пока ничего не скачано"].exists)
        let done = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        attachScreenshot("downloads-cache-only")
        done.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player opens")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Чёрный клевер'")).firstMatch
            .waitForExistence(timeout: 10), "with that title")
        attachScreenshot("cache-play")
    }

    /// Watched from the cache and on to the next episode: the one before
    /// leaves the cache at once (2.57.7; it stayed till a day later).
    func testEpisodeBeforeLeavesTheCacheWhenTheNextStarts() throws {
        openDownloads(["-UITestCache", "YES"])
        let first = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        attachScreenshot("cache-before")
        first.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player opens")
        let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Серия 2'")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 15), "the next episode in the strip")
        Thread.sleep(forTimeInterval: 6)
        second.tap()
        // The cache moves on a few seconds after the episode starts.
        Thread.sleep(forTimeInterval: 10)
        shrink()
        app.buttons["tab.downloads"].tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 15), "episode 1 left the cache")
        attachScreenshot("cache-after")
    }

    /// Without internet a cached episode plays from «Скачанное» (2.57.8).
    func testOfflineCachePlaysFromDownloads() throws {
        openDownloads(["-UITestCache", "YES", "-UITestOffline"])
        let first = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        attachScreenshot("offline-downloads")
        first.tap()
        checkPlaysOffline("offline-from-downloads")
    }

    /// And from «Продолжить просмотр» in the feed.
    func testOfflineCachePlaysFromFeed() throws {
        openDownloads(["-UITestCache", "YES", "-UITestOffline"])
        XCTAssertTrue(app.staticTexts["В кэше"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["tab.feed"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier == 'continue.card' AND label BEGINSWITH 'Чёрный клевер 2'")).firstMatch
        XCTAssertTrue(waitHittable(card), "the title is there to continue")
        card.tap()
        checkPlaysOffline("offline-from-feed")
    }

    /// A saved episode opens from the feed without internet too.
    func testOfflineDownloadPlaysFromFeed() throws {
        openDownloads(["-UITestSaved", "YES", "-UITestOffline"])
        XCTAssertTrue(app.staticTexts["Серия 1"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["tab.feed"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier == 'continue.card' AND label BEGINSWITH 'Чёрный клевер 2'")).firstMatch
        XCTAssertTrue(waitHittable(card), "the title is there to continue")
        card.tap()
        checkPlaysOffline("offline-download-from-feed")
    }

    /// The player opens and plays, with the marks found ahead.
    private func checkPlaysOffline(_ name: String) {
        let opened = playerScreen.waitForExistence(timeout: 10)
        let button = app.buttons["player.playPause"].firstMatch
        let plays = opened && wait({ self.seen(button)?.label == "Пауза" }, timeout: 15)
        attachScreenshot(name)
        XCTAssertTrue(opened, "the player opens")
        XCTAssertTrue(plays, "the video plays without internet")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Доступны только скачанные'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Поиск не удался"].exists, "nothing is looked for without internet")
        XCTAssertFalse(app.staticTexts["Не найдены"].exists, "the marks kept with the file are used")
        // The comments say it in words, not with the system's error (2.57.10).
        let comments = app.buttons["player.comments"].firstMatch
        XCTAssertTrue(comments.waitForExistence(timeout: 5))
        XCTAssertTrue(wait({ comments.label.contains("Нет интернета") }, timeout: 10), comments.label)
        comments.tap()
        XCTAssertTrue(app.buttons["Повторить"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Нет интернета"].firstMatch.exists)
        attachScreenshot(name + "-comments")
    }

    /// The site answers late: a cached episode starts all the same, from
    /// «Скачанное» and from the feed; its other episodes come after (2.58.4).
    func testCachedEpisodeDoesNotWaitForTheSite() throws {
        for feed in [false, true] {
            openDownloads(["-UITestCache", "YES", "-UITestSlowEpisodes"])
            let first = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 10))
            if feed {
                app.buttons["tab.feed"].tap()
                XCTAssertTrue(waitHittable(blackClover), "the title is there to continue")
                blackClover.tap()
            } else {
                first.tap()
            }
            XCTAssertTrue(playerScreen.waitForExistence(timeout: 3), "at once")
            let button = app.buttons["player.playPause"].firstMatch
            XCTAssertTrue(wait({ self.seen(button)?.label == "Пауза" }, timeout: 4), "and it plays")
            attachScreenshot(feed ? "cached-at-once-feed" : "cached-at-once")
            let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Серия 2'")).firstMatch
            XCTAssertTrue(second.waitForExistence(timeout: 12), "the list came while it played")
            attachScreenshot(feed ? "cached-list-came-feed" : "cached-list-came")
        }
    }

    private var blackClover: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == 'continue.card' AND label BEGINSWITH 'Чёрный клевер 2'")).firstMatch
    }

    /// An episode not here in full waits for the site: its late answer must
    /// not open the player over the screen opened meanwhile (2.58.3).
    func testLateAnswerDoesNotOpenThePlayerElsewhere() throws {
        openDownloads(["-UITestCache", "YES", "-UITestSlowEpisodes"])
        let coming = app.staticTexts["Серия 2 · AniLibria · 1080p · качается 42%"].firstMatch
        XCTAssertTrue(coming.waitForExistence(timeout: 10))
        coming.tap()
        app.buttons["tab.settings"].tap()
        XCTAssertFalse(playerScreen.waitForExistence(timeout: 9), "the player opened by itself")
        attachScreenshot("late-answer")
        // Staying, it opens as before.
        app.buttons["tab.downloads"].tap()
        coming.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 12), "the tap still works")
    }

    /// The same for a card of «Продолжить просмотр».
    func testLateAnswerDoesNotOpenFromTheFeed() throws {
        openDownloads(["-UITestCache", "YES", "-UITestSlowEpisodes"])
        // Not on the phone any more: it has to wait for the site.
        let first = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.swipeLeft()
        app.buttons["Удалить"].firstMatch.tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        app.buttons["tab.feed"].tap()
        XCTAssertTrue(waitHittable(blackClover), "the title is there to continue")
        // The list asked for with the removal comes first: past that, the
        // tap's own answer is five seconds away.
        Thread.sleep(forTimeInterval: 6)
        blackClover.tap()
        app.buttons["tab.settings"].tap()
        XCTAssertFalse(playerScreen.waitForExistence(timeout: 9), "the player opened by itself")
        app.buttons["tab.feed"].tap()
        blackClover.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 12), "the tap still works")
    }

    /// Tapped, nothing happened, so it was removed: it must not open after all.
    func testCachedEpisodeRemovedAfterATapDoesNotOpen() throws {
        openDownloads(["-UITestCache", "YES", "-UITestSlowEpisodes"])
        let coming = app.staticTexts["Серия 2 · AniLibria · 1080p · качается 42%"].firstMatch
        XCTAssertTrue(coming.waitForExistence(timeout: 10))
        // The feed asked for the same list as the app opened: past that, the
        // tap's own answer is five seconds away.
        Thread.sleep(forTimeInterval: 6)
        coming.tap()
        coming.swipeLeft()
        app.buttons["Удалить"].firstMatch.tap()
        XCTAssertFalse(playerScreen.exists, "removed before the answer")
        XCTAssertTrue(coming.waitForNonExistence(timeout: 5), "it left the cache")
        XCTAssertFalse(playerScreen.waitForExistence(timeout: 9), "the removed episode opened by itself")
        attachScreenshot("cache-removed")
    }

    /// A swipe and «Удалить» are not a tap on the row.
    func testRemovedCachedEpisodeDoesNotOpen() throws {
        openDownloads(["-UITestCache", "YES", "-UITestSlowEpisodes"])
        let first = app.staticTexts["Серия 1 · AniLibria · 1080p · 812 МБ"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.swipeLeft()
        let delete = app.buttons["Удалить"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        attachScreenshot("cache-swiped")
        delete.tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 5), "it left the cache")
        let second = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Серия 2 · AniLibria'")).firstMatch
        XCTAssertTrue(second.exists, "the other one stays")
        XCTAssertFalse(playerScreen.waitForExistence(timeout: 8), "deleting is not a tap")
    }

    /// The cache is not in Settings.
    func testCacheIsNotInSettings() throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestCache", "YES"]
        app.launch()
        app.buttons["Настройки"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Аккаунты и синхронизация"].firstMatch.waitForExistence(timeout: 10))
        let about = app.staticTexts["О программе"].firstMatch
        for _ in 0..<6 where !about.exists { app.swipeUp() }
        XCTAssertTrue(about.exists)
        XCTAssertFalse(app.staticTexts["В кэше"].exists)
        XCTAssertFalse(app.staticTexts["Серия 2 · AniLibria · 1080p · качается 42%"].exists)
    }

    /// One switch for the sync; the saved versions are a page of their own.
    func testSyncPageHasOneSwitchAndVersions() throws {
        app.buttons["Настройки"].firstMatch.tap()
        let row = app.buttons["Синхронизация"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let sync = app.switches["sync.switch"].firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        XCTAssertEqual(sync.value as? String, "1")
        for old in ["Автоматически", "Включать вход в аккаунт"] { XCTAssertFalse(app.switches[old].exists) }
        attachScreenshot("sync-on")
        let knob = sync.switches.firstMatch.exists ? sync.switches.firstMatch : sync
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(wait({ sync.value as? String == "0" }), "it turned off")
        attachScreenshot("sync-off")
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(wait({ sync.value as? String == "1" }), "and on again")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Сохранённые версии'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Сохранить сейчас"].waitForExistence(timeout: 10))
        attachScreenshot("versions")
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

    /// An episode opened where it was left says only its name under the
    /// title: «· продолжаем с 5:33» was taken away (2.59.6).
    func testResumedEpisodeSaysOnlyItsName() throws {
        try openPlayer()
        let forward = app.buttons["player.forward10"].firstMatch
        for _ in 0..<3 { pressWhilePlaying(forward, dx: 0.5) }
        let time = app.staticTexts["player.time"].firstMatch
        XCTAssertTrue(wait({ self.seen(forward) != nil && (self.seconds(time) ?? 0) >= 25 }, timeout: 20), "moved on")
        Thread.sleep(forTimeInterval: 6)
        app.terminate()
        app.launch()
        try openPlayer()
        XCTAssertTrue(wait({ self.seen(forward) != nil && (self.seconds(time) ?? 0) >= 20 }, timeout: 20),
                      "the episode went on where it was left")
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Серия'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5), "the episode's line is under the title")
        attachScreenshot("resumed-line")
        XCTAssertFalse(line.label.contains("продолжаем"), line.label)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'продолжаем'")).firstMatch.exists)
    }

    /// The episode to go on with has no frame of its own colour around its
    /// picture on the title page: nobody could tell what it was for.
    func testNoFrameAroundTheCurrentEpisode() throws {
        try openTitle()
        let rows = app.buttons.matching(identifier: "episode.row")
        XCTAssertTrue(waitHittable(rows.firstMatch, timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("title-row")
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let k = CGFloat(image.width) / app.windows.firstMatch.frame.width
        for n in 0..<3 {
            // The left edge of the picture, clear of its round corners.
            let f = rows.element(boundBy: n).frame
            let edge = CGRect(x: (f.minX + 16.7) * k, y: (f.minY + 34) * k, width: 1, height: 44 * k)
            let strip = try XCTUnwrap(image.cropping(to: edge.integral))
            var d = [UInt8](repeating: 0, count: strip.height * 4)
            CGContext(data: &d, width: 1, height: strip.height, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
            let violet = stride(from: 0, to: d.count, by: 4).filter { Int(d[$0 + 2]) > 200 && Int(d[$0]) > 120 && Int(d[$0 + 1]) < 140 }.count
            XCTAssertLessThan(violet, strip.height / 2, "row \(n): \(violet) of \(strip.height) are the frame's colour")
        }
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

    /// The line under the video rides on its lower edge into the small window
    /// and back, never staying behind or vanishing in place. The move is ten
    /// times slower here, so frames in the middle of it can be read.
    func testScrubberMovesWithTheWindow() throws {
        app.terminate()
        app.launchArguments += ["-UITestSlowMotion"]
        app.launch()
        try openPlayer()
        let line = app.descendants(matching: .any)["Перемотка"]
        XCTAssertTrue(line.waitForExistence(timeout: 30), "the video plays and its line shows")
        // To the middle, so the watched part of the line can be seen.
        line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        Thread.sleep(forTimeInterval: 1)
        // A flick past the point where it closes: the slow move does the rest.
        let video = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let lower = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        video.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0)
        let down = middleFrames(small: true)
        XCTAssertGreaterThan(down.onEdge, 1, "on the way down the line rides on the video")
        XCTAssertEqual(down.apart, 0, "on the way down the line never leaves the video's lower edge")
        XCTAssertFalse(down.back, "once faded, it doesn't come back on the way down")
        attachScreenshot("line-mini")
        app.descendants(matching: .any)["player.mini"].tap()
        let up = middleFrames(small: false)
        XCTAssertGreaterThan(up.onEdge, 1, "on the way up the line rides on the video")
        XCTAssertEqual(up.apart, 0, "on the way up the line never leaves the video's lower edge")
        XCTAssertFalse(up.back, "once shown, it doesn't go away on the way up")
        XCTAssertTrue(line.waitForExistence(timeout: 5), "the line is there on the open player")
    }

    /// Under the video, beside the seasons: where the skips came from; a tap
    /// lists them. The comments come last, under the episodes.
    func testSkipsCardAndCommentsBelow() throws {
        try openPlayer()
        let skips = app.buttons["player.skips"]
        XCTAssertTrue(skips.waitForExistence(timeout: 10), "the «Пропуски» card is under the video")
        let comments = app.buttons["player.comments"]
        if !comments.exists { app.swipeUp() }
        XCTAssertTrue(comments.waitForExistence(timeout: 10), "the comments are there")
        XCTAssertGreaterThan(comments.frame.minY, skips.frame.maxY, "the comments are below the skips")
        attachScreenshot("skips-card")
        if !skips.isHittable { app.swipeDown() }
        skips.tap()
        XCTAssertTrue(app.navigationBars["Пропуски"].waitForExistence(timeout: 5), "a tap lists the skips")
        // A row is the part, its time and in a word where it came from.
        let wrong = app.buttons.matching(identifier: "skips.fix").firstMatch
        if wrong.waitForExistence(timeout: 30) {
            for gone in ["озвучка", "кнопкой", "пропускается сам", "Только метки"] {
                XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", gone)).firstMatch.exists,
                               "no «\(gone)» in the list")
            }
            let sources = app.staticTexts.matching(identifier: "skips.source").allElementsBoundByIndex.map(\.label)
            XCTAssertEqual(sources.count, app.buttons.matching(identifier: "skips.fix").count, "every row has its source")
            XCTAssertTrue(sources.allSatisfy { ["AnimeLib", "Kodik", "AniSkip", "Anime-Skip", "AniLibria", "Алгоритм", "Вы"].contains($0) }, "\(sources)")
            // The marks right under the title, «Пересчитать» under them.
            let bar = app.navigationBars["Пропуски"].frame
            XCTAssertLessThan(wrong.frame.minY - bar.maxY, 45, "no wide gap under «Пропуски»: \(wrong.frame) under \(bar)")
            let recount = app.buttons["skips.recount"]
            XCTAssertTrue(recount.waitForExistence(timeout: 5), "«Пересчитать» under the marks")
            XCTAssertGreaterThan(recount.frame.minY, wrong.frame.maxY)
            XCTAssertTrue(recount.isHittable, "the button fits in the list")
            let add = app.buttons["skips.add"]
            XCTAssertTrue(add.isHittable, "«Добавить метку» beside it")
            XCTAssertEqual(add.frame.midY, recount.frame.midY, accuracy: 2, "in one row")
        }
        attachScreenshot("skips-list")
        // A cross instead of «Готово».
        XCTAssertFalse(app.buttons["Готово"].exists)
        app.buttons["skips.close"].tap()
        XCTAssertTrue(wait({ !self.app.navigationBars["Пропуски"].exists }, timeout: 5), "the cross closes the list")
    }

    /// «Пересчитать» looks again where the list is: the title, the window and
    /// the buttons stay in place while the marks are found anew.
    func testRecountKeepsListInPlace() throws { try recountKeepsListInPlace(turned: false) }

    /// The same turned on its side: the iPad's column, the iPhone's sheet.
    func testRecountKeepsListInPlaceTurned() throws { try recountKeepsListInPlace(turned: true) }

    private func recountKeepsListInPlace(turned: Bool) throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestFromStart", "-UITestSlowSkips"]
        app.launch()
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        // The iPad turns first and lists the marks in its column; the iPhone's
        // video fills the turned screen, so its list is opened upright.
        if turned && pad { XCUIDevice.shared.orientation = .landscapeLeft }
        try openPlayer()
        let skips = app.buttons["player.skips"]
        XCTAssertTrue(skips.waitForExistence(timeout: 10), "the «Пропуски» card is under the video")
        let fix = app.buttons.matching(identifier: "skips.fix").firstMatch
        let bar = app.navigationBars["Пропуски"]
        XCTAssertTrue(wait({
            if !bar.exists { if skips.isHittable { skips.tap() } }
            else if !fix.exists { self.app.buttons["skips.close"].tap() }
            return fix.exists
        }, timeout: 60), "the list has marks")
        if turned && !pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(wait({ self.app.windows.firstMatch.frame.width > self.app.windows.firstMatch.frame.height }, timeout: 5))
            sleep(1)
        }
        let recount = app.buttons["skips.recount"]
        XCTAssertTrue(waitHittable(recount), "«Пересчитать» is there")
        let title = bar.frame, button = recount.frame
        attachScreenshot("recount-before")
        recount.tap()
        // Frame by frame while it looks again and when it is found.
        var titles: [CGFloat] = [], buttons: [CGFloat] = [], looked = false
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            if bar.exists { titles.append(bar.frame.minY) }
            if recount.exists { buttons.append(recount.frame.minY); if !recount.isEnabled { looked = true } }
        }
        XCTAssertTrue(looked, "it looked again: «Пересчитать» greyed meanwhile")
        attachScreenshot("recount-after")
        XCTAssertTrue(bar.exists, "the list stays open")
        XCTAssertTrue(titles.allSatisfy { abs($0 - title.minY) < 2 }, "the title stays at \(title.minY): \(titles)")
        XCTAssertTrue(buttons.allSatisfy { abs($0 - button.minY) < 2 }, "the buttons stay at \(button.minY): \(buttons)")
        app.buttons["skips.close"].tap()
    }

    /// «Исправить» beside a mark: the panel under the video sets the part by
    /// watching; saved, it is the user's and counted in Settings.
    func testFixIsSavedAndCounted() throws {
        try openPlayer()
        let skips = app.buttons["player.skips"]
        XCTAssertTrue(skips.waitForExistence(timeout: 10), "the «Пропуски» card is under the video")
        let fix = app.buttons.matching(identifier: "skips.fix").firstMatch
        XCTAssertTrue(wait({
            if !self.app.navigationBars["Пропуски"].exists { if skips.isHittable { skips.tap() } }
            else if !fix.exists { self.app.buttons["skips.close"].tap() }
            return fix.exists
        }, timeout: 40), "a mark has the button")
        attachScreenshot("skips-fix")
        fix.tap()
        let panel = app.otherElements["fix.panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "the panel opens under the video")
        XCTAssertFalse(app.navigationBars["Пропуски"].exists, "the list is gone")
        let video = app.otherElements["player.video"].firstMatch
        if video.exists { XCTAssertGreaterThan(panel.frame.minY, video.frame.maxY - 1, "under the video, which goes on") }
        let end = app.buttons["fix.to.time"]
        let before = end.label
        app.buttons.matching(NSPredicate(format: "label == %@", "+1 с")).element(boundBy: 1).tap()
        XCTAssertTrue(wait({ end.label != before }, timeout: 3), "+1 с moves the end: \(before) → \(end.label)")
        attachScreenshot("skips-fix-panel")
        app.buttons["fix.save"].tap()
        XCTAssertTrue(wait({ !panel.exists }, timeout: 5), "saved, the panel goes")
        XCTAssertTrue(wait({ skips.label.contains("Вы") }, timeout: 5), "the card says it is the user's: \(skips.label)")
        // Kept after a restart, counted in Settings.
        app.terminate()
        app.launch()
        app.buttons["Настройки"].firstMatch.tap()
        let row = app.buttons["settings.skipReports"].firstMatch
        XCTAssertTrue(wait({ if !row.isHittable { self.app.swipeUp() }; return row.isHittable }, timeout: 15),
                      "the reports are in Settings")
        XCTAssertTrue(row.label.contains("Исправленные пропуски"), "counted: \(row.label)")
        XCTAssertFalse(row.label.hasSuffix(" 0"), "counted: \(row.label)")
        row.tap()
        let share = app.buttons["Поделиться файлом"]
        XCTAssertTrue(share.waitForExistence(timeout: 5), "they can be shared")
        attachScreenshot("skips-reports")
        // The share sheet comes up whole, by the row (on iPad it was an empty
        // strip at the top of the screen).
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the share sheet opens")
        XCTAssertGreaterThan(sheet.frame.height, 150, "with its actions: \(sheet.frame)")
        attachScreenshot("skips-reports-share")
    }

    /// A filler episode is marked on the title's page and in the player's
    /// row; the others carry nothing. (The test title's 2nd one is filler.)
    func testFillerIsMarked() throws {
        try openTitle()
        let mark = app.staticTexts.matching(identifier: "episode.filler")
        XCTAssertTrue(mark.firstMatch.waitForExistence(timeout: 10), "the filler is marked on the title's page")
        XCTAssertEqual(mark.count, 1, "only the filler one")
        attachScreenshot("filler-title")
        let row = app.buttons.matching(identifier: "episode.row").firstMatch
        XCTAssertTrue(waitHittable(row), "the first episode can be pressed")
        row.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
        XCTAssertTrue(wait({ mark.allElementsBoundByIndex.contains { $0.isHittable } }, timeout: 10),
                      "marked in the player's row too")
        attachScreenshot("filler-player")
    }

    /// Full screen, the buttons hidden by a tap: the line fades where it stood
    /// over them and only then goes down to the video's edge. It jumped down
    /// first and faded there (2.59.7).
    func testLineFadesWhereItStood() throws {
        app.terminate()
        app.launchArguments += ["-UITestSlowFade"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 30), "the buttons hide by themselves")
        let upright = line.frame
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: upright.midX, dy: upright.minY - 60))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160)))
        XCTAssertTrue(wait({ line.frame.width > upright.width + 50 || line.frame.minY > upright.minY + 50 }, timeout: 10),
                      "full screen")
        XCTAssertTrue(wait({ (line.value as? String) == "скрыта" }, timeout: 10), "faded in full screen")
        let video = app.otherElements["player.video"].firstMatch
        let f = video.frame
        let spot = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.minY + f.height * 0.4))
        spot.tap()
        XCTAssertTrue(wait({ (line.value as? String) == "с кнопками" }, timeout: 5), "a tap shows the buttons")
        XCTAssertLessThan(line.frame.maxY, video.frame.maxY - 10, "the line stands over the buttons")
        // Not so soon that the second tap is taken for a double one.
        Thread.sleep(forTimeInterval: 0.5)
        spot.tap()
        XCTAssertTrue(wait({ (line.value as? String) == "скрыта" }, timeout: 5), "a tap hides them")
        attachScreenshot("line-fading")
        XCTAssertLessThan(line.frame.maxY, video.frame.maxY - 10,
                          "it fades where it stood: \(line.frame) on \(video.frame)")
        XCTAssertTrue(wait({ abs(line.frame.maxY - video.frame.maxY) < 2 }, timeout: 8),
                      "faded, it goes back to the video's edge: \(line.frame) on \(video.frame)")
    }

    /// With the buttons hidden, the line under the video goes along with the
    /// turn into full screen and back, as it does with the buttons shown.
    func testLineFollowsFullScreenWithButtonsHidden() throws {
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 20), "the buttons hide by themselves")
        let upright = line.frame
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: upright.midX, dy: upright.minY - 60))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160)))
        // Only faded in full screen: still there, and moved along with the video.
        // On a phone it turns sideways and widens; an iPad's stays upright and moves down.
        XCTAssertTrue(wait({ line.exists && (line.frame.width > upright.width + 50 || line.frame.minY > upright.minY + 50) },
                           timeout: 10),
                      "the line went into full screen with the video")
        XCTAssertTrue(line.exists, "the line wasn't taken away")
        // Hidden, it stays on the video's edge as it rode in, the whole width:
        // moved in to where it stands with the buttons, it slid across the
        // picture during the turn (2.56.3).
        XCTAssertTrue(wait({ (line.value as? String) == "скрыта" }, timeout: 5), "faded in full screen")
        let video = app.otherElements["player.video"].firstMatch
        XCTAssertTrue(video.exists, "the video's frame is known")
        XCTAssertEqual(line.frame.width, video.frame.width, accuracy: 2,
                       "the hidden line keeps to the video's edge: \(line.frame) on \(video.frame)")
        XCTAssertEqual(line.frame.maxY, video.frame.maxY, accuracy: 2, "on its lower edge")
        let window = app.windows.firstMatch
        attachScreenshot("line-full")
        let top = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 200)))
        let back = wait({ line.exists && abs(line.frame.width - upright.width) < 2 }, timeout: 10)
        if !back { attachScreenshot("line-not-back") }
        XCTAssertTrue(back, "the line came back with the video: \(line.frame) on \(video.frame), was \(upright)")
        XCTAssertEqual(line.frame.minY, upright.minY, accuracy: 2, "under the video, where it was")
        XCTAssertNotEqual(line.value as? String, "скрыта", "and it shows again")
        attachScreenshot("line-back")
    }

    /// With the buttons shown, the line takes its new length at once and
    /// keeps it the whole turn, into full screen and back, as in 2.55: it
    /// doesn't creep along with the video's edge (2.57). The turn is slowed
    /// and looked at picture by picture.
    func testLineTurnsWithTheVideo() throws {
        app.terminate()
        app.launchArguments += ["-UITestSlowTurn"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let play = app.buttons["player.playPause"].firstMatch
        XCTAssertTrue(wait({ self.seen(play)?.label == "Пауза" }, timeout: 40), "the video plays")
        let button = app.buttons["player.fullScreen"].firstMatch
        for (label, full) in [("Во весь экран", false), ("Свернуть", true)] {
            XCTAssertTrue(wait({ self.seen(button, full: full)?.label == label }, timeout: 30), "the button offers «\(label)»")
            // A press waits until the app is still again: the pictures are
            // taken alongside it, from before the press until after the turn.
            let shots = Shots()
            let taking = DispatchQueue(label: "shots")
            taking.async {
                while !shots.done { shots.add(XCUIScreen.main.screenshot().image) }
            }
            pressWhilePlaying(button, dx: 0.5, full: full)
            Thread.sleep(forTimeInterval: 2)
            shots.done = true
            taking.sync {}
            let pictures = shots.images
            let lengths = pictures.map(lineLength)
            XCTAssertGreaterThan(pictures.count, 10, "pictures of the turn")
            // Upright, the line is as wide as the screen; in full screen it
            // is longer. In between, it may only pass, never stay.
            let upright = Double(pictures[0].cgImage.map { min($0.width, $0.height) } ?? 0) * 0.98
            // The length seen most often, not the greatest: a streak in the
            // picture itself can pass for a longer line.
            let long = Dictionary(grouping: lengths.filter { Double($0) > upright * 1.3 }) { $0 / 30 }
            let longest = Double(long.values.max { $0.count < $1.count }?.max() ?? 0)
            guard longest > upright * 1.3 else {
                // An iPad doesn't turn: the line keeps its length.
                XCTAssertTrue(pad, "«\(label)»: the line is seen at its full-screen length (\(lengths))")
                continue
            }
            let low = upright + 0.2 * (longest - upright), high = upright + 0.8 * (longest - upright)
            // Only the way from one length to the other counts.
            let whole = lengths.indices.filter { Double(lengths[$0]) > longest * 0.95 }
            let way = full ? (whole.last ?? 0)..<lengths.count : 0..<(whole.first ?? lengths.count)
            let creeping = way.filter { Double(lengths[$0]) > low && Double(lengths[$0]) < high }
            if let i = creeping.first {
                let a = XCTAttachment(image: pictures[i])
                a.name = "line-creeps-\(label)"
                a.lifetime = .keepAlways
                add(a)
            }
            XCTAssertLessThan(creeping.count, 3,
                              "«\(label)»: the line creeps along with the video in \(creeping.count) of \(pictures.count) pictures (\(Int(upright)) → \(Int(longest)): \(lengths))")
        }
    }

    /// Pictures of the screen taken on another thread.
    private final class Shots: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [UIImage] = []
        var done = false
        func add(_ i: UIImage) { lock.lock(); list.append(i); lock.unlock() }
        var images: [UIImage] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// How long the line is, in pixels, whatever its slant: the longest
    /// unbroken straight run of thin points of its colours (not a picture,
    /// a button or the page under the video).
    private func lineLength(_ image: UIImage) -> Int { findLine(image)?.length ?? 0 }

    private struct FoundLine {
        let length: Int, ux: Double, uy: Double, points: [(Double, Double)]
        let data: [UInt8], width: Int, height: Int
    }

    /// A second whole line apart from the first: while the buttons fade the
    /// line was drawn twice, and one of the two jumped off the video (2.57.4).
    private func twoLines(_ image: UIImage) -> Bool {
        guard let first = findLine(image, tinted: true), first.length > 300,
              let second = findLine(image, tinted: true, awayFrom: first) else { return false }
        // The line is some points thick and bright blue: the plate's own
        // edge is thinner, the covers on the page still coming are darker.
        func blue(_ x: Double, _ y: Double) -> Bool {
            let xi = Int(x), yi = Int(y)
            guard xi >= 0, yi >= 0, xi < second.width, yi < second.height else { return false }
            let i = (yi * second.width + xi) * 4
            return second.data[i + 2] > 120 && Int(second.data[i + 2]) - Int(second.data[i + 1]) > 20
        }
        let solid = second.points.filter { p in
            (-4...4).filter { blue(p.0 - second.uy * Double($0), p.1 + second.ux * Double($0)) }.count >= 4
        }
        guard Double(solid.count) >= Double(second.points.count) * 0.6 else { return false }
        // Unbroken: the marks of what was watched under the covers of the
        // episodes lie on one line too, but with gaps between the cards.
        let along = second.points.map { $0.0 * second.ux + $0.1 * second.uy }
        guard let from = along.min(), let to = along.max(), to > from else { return false }
        let covered = Set(along.map { Int(($0 - from) / 12) }).count
        guard Double(covered) >= (to - from) / 12 * 0.85 else { return false }
        // As long as the line itself: a card's violet frame on the page
        // under an iPad's video is far shorter.
        return Double(second.length) > Double(first.length) * 0.6
            && Double(second.points.count) >= Double(second.length) * 0.6
    }

    /// `tinted`: any bluish point, as the line is while it fades over the
    /// plain plate of -UITestPlainVideo, not only its own colours.
    /// `awayFrom`: only points well off that line.
    private func findLine(_ image: UIImage, tinted: Bool = false, awayFrom other: FoundLine? = nil) -> FoundLine? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Watched (violet) and the parts to skip (PlayerScrubber.color).
        let colours = [(153, 110, 234), (128, 158, 242), (217, 140, 217), (240, 158, 77), (189, 179, 219)]
        func line(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < w, y < h else { return false }
            let i = (y * w + x) * 4
            let p = (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
            if tinted { return p.2 > 60 && p.2 - p.1 > 20 }
            return colours.contains { abs($0.0 - p.0) < 30 && abs($0.1 - p.1) < 30 && abs($0.2 - p.2) < 30 }
        }
        let r = max(6, w / 80)
        var points: [(Double, Double)] = []
        for y in stride(from: 0, to: h, by: 3) {
            for x in stride(from: 0, to: w, by: 3) where line(x, y) {
                var near = 0
                for k in 0..<16 {
                    let a = Double(k) * .pi / 8
                    if line(x + Int(cos(a) * Double(r)), y + Int(sin(a) * Double(r))) { near += 1 }
                }
                if near <= 4 { points.append((Double(x), Double(y))) }
            }
        }
        if let o = other, let p0 = o.points.first {
            points = points.filter { abs(($0.0 - p0.0) * o.uy - ($0.1 - p0.1) * o.ux) > 24 }
        }
        guard points.count >= 20 else { return nil }
        // The straight line through most of them, by trying pairs.
        var rng = SystemRandomNumberGenerator()
        var best = 0.0
        var bestLine = (0.0, 0.0, [(Double, Double)]())
        for _ in 0..<300 {
            let a = points[Int.random(in: 0..<points.count, using: &rng)]
            let b = points[Int.random(in: 0..<points.count, using: &rng)]
            let dx = b.0 - a.0, dy = b.1 - a.1, n = (dx * dx + dy * dy).squareRoot()
            guard n >= 50 else { continue }
            let ux = dx / n, uy = dy / n
            let near = points.filter { abs(($0.0 - a.0) * uy - ($0.1 - a.1) * ux) < 5 }
            let along = near.map { ($0.0 - a.0) * ux + ($0.1 - a.1) * uy }.sorted()
            var start = along[0]
            for k in 1..<along.count {
                // The knob breaks it: a gap that short still counts.
                if along[k] - along[k - 1] > Double(max(w, h)) * 0.05 { start = along[k] }
                if along[k] - start > best { best = along[k] - start; bestLine = (ux, uy, near) }
            }
        }
        return FoundLine(length: Int(best), ux: bestLine.0, uy: bestLine.1, points: bestLine.2,
                         data: data, width: w, height: h)
    }

    /// With the buttons hidden, the line keeps to the video's lower edge the
    /// whole turn, into full screen and back, and moves with it: it doesn't
    /// jump ahead of the video across the picture (2.57.1). The turn is
    /// looked at picture by picture, at its own speed: slowed, the line's
    /// own curve was slowed too and the fault didn't show.
    func testLineTurnsWithTheVideoButtonsHidden() throws {
        app.terminate()
        app.launchArguments += ["-UITestPlainVideo"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        let upright = line.frame
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: upright.midX, dy: upright.minY - 60))
        let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let turns: [(String, () -> Void)] = [
            ("into full screen", { from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160))) }),
            ("back", { top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 200))) })
        ]
        // The turn itself is short and only a few pictures fall in it:
        // three times each way.
        for (name, turn) in turns + turns + turns {
            let pictures = shootTurn(turn)
            XCTAssertGreaterThan(pictures.count, 5, "pictures of the turn")
            let off = pictures.indices.filter { lineOffTheVideo(pictures[$0]) }
            if let i = off.first {
                let a = XCTAttachment(image: pictures[i])
                a.name = "line-off-the-video-\(name)"
                a.lifetime = .keepAlways
                add(a)
            }
            XCTAssertEqual(off.count, 0,
                           "\(name): the line leaves the video's edge in \(off.count) of \(pictures.count) pictures")
        }
    }

    /// Into full screen and back while the buttons are still coming or
    /// going: the line keeps to the video's edge, it doesn't jump (2.57.5).
    /// The buttons' fade is stretched to 2 s, so the turn falls in it.
    func testLineFollowsTheVideoWhileTheButtonsFade() throws {
        app.terminate()
        app.launchArguments += ["-UITestPlainVideo", "-UITestSlowFade"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        Thread.sleep(forTimeInterval: 2.5)
        let upright = line.frame
        let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: upright.midX, dy: upright.minY - 60))
        let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let into = { from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160))) }
        let back = { top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 200))) }
        // A tap on the video, below «play», shows or hides them at the touch
        // (by an edge it waits for a second one).
        func tapVideo() {
            let f = video.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: f.minX + f.width * 0.5, dy: f.minY + f.height * 0.8)).tap()
        }
        // Each time from the buttons hidden: one tap and they start coming;
        // or they come, and a second tap sends them going. The swipe follows.
        func check(_ name: String, going: Bool, _ turn: @escaping () -> Void) {
            let pictures = shootTurn({
                tapVideo()
                if going { Thread.sleep(forTimeInterval: 2.2); tapVideo() }
                turn()
            })
            XCTAssertGreaterThan(pictures.count, 5, "pictures of the turn")
            let off = pictures.indices.filter { lineOffTheVideo(pictures[$0], plate: true) || twoLines(pictures[$0]) }
            if let i = off.first {
                let a = XCTAttachment(image: pictures[i])
                a.name = "line-jumps-\(name)"
                a.lifetime = .keepAlways
                add(a)
            }
            XCTAssertEqual(off.count, 0,
                           "\(name): the line leaves the video's edge in \(off.count) of \(pictures.count) pictures")
        }
        for _ in 0..<2 {
            check("into full screen as the buttons come", going: false, into)
            check("back as the buttons come", going: false, back)
            check("into full screen as the buttons go", going: true, into)
            check("back as the buttons go", going: true, back)
        }
    }

    /// The three seconds of the buttons run out in the middle of a turn
    /// (slowed here): they stay to its end, so the line under the video
    /// doesn't change halfway and jump (2.57.13), and go away after it.
    func testButtonsStayThroughTheTurn() throws {
        app.terminate()
        app.launchArguments += ["-UITestPlainVideo", "-UITestSlowTurn"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        // Paused, they stay: gone, the video is on its way.
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        let base = app.coordinate(withNormalizedOffset: .zero)
        // The slowed turn is over some 5.8 s after the swipe on an iPad, 3 s on
        // a phone; the buttons go three seconds later.
        let minimum: TimeInterval = pad ? 2 : 0.3
        for into in [true, false] {
            let f = video.frame
            let from = base.withOffset(CGVector(dx: f.midX, dy: into ? f.maxY - 60 : f.minY + f.height * 0.3))
            let shots = Shots()
            let taking = DispatchQueue(label: "shots")
            base.withOffset(CGVector(dx: f.minX + f.width * 0.1, dy: f.minY + f.height * 0.55)).tap()
            Thread.sleep(forTimeInterval: 0.6)
            taking.async {
                while !shots.done { shots.add(XCUIScreen.main.screenshot().image) }
            }
            from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: into ? -160 : 200)),
                       withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 5)
            shots.done = true
            taking.sync {}
            let still = Date()
            XCTAssertTrue(wait({ (line.value as? String) != "с кнопками" }, timeout: 15), "they go away after it")
            XCTAssertGreaterThan(Date().timeIntervalSince(still), minimum, "into \(into): not at once, but three seconds after it")
            let seen = shots.images.map(plateAndLine)
            // On the way: the video neither as it was nor as it ends up. An
            // iPad's only moves down the screen.
            func same(_ a: PlateAndLine, _ b: PlateAndLine) -> Bool {
                abs(a.plate - b.plate) < 0.04 * b.plate && abs(a.middle - b.middle) < 12
            }
            let turning = seen.indices.filter { !same(seen[$0], seen[0]) && !same(seen[$0], seen[seen.count - 1]) }
            XCTAssertGreaterThan(turning.count, 5, "pictures of the turn")
            // With its buttons the line is there in full screen as well.
            let gone = turning.filter { seen[$0].line < 150 }
            if let i = gone.first {
                let a = XCTAttachment(image: shots.images[i])
                a.name = "line-gone-in-the-turn"
                a.lifetime = .keepAlways
                add(a)
            }
            XCTAssertEqual(gone.count, 0, "into \(into): the buttons went away during the turn")
            XCTAssertTrue(wait({ (line.value as? String) == (into ? "скрыта" : "видна") }, timeout: 10), "they go away after it")
            Thread.sleep(forTimeInterval: 4)
            // Upright it lies on the video's edge again (in full screen it
            // stood over the buttons and fades there).
            if !into {
                XCTAssertEqual(line.frame.width, video.frame.width, accuracy: 2, "the line has come to rest on the video's edge")
                XCTAssertEqual(line.frame.maxY, video.frame.maxY, accuracy: 2, "on its lower edge")
            }
        }
    }

    /// Turn after turn without a stop: the buttons still go away afterwards,
    /// and a tap brings them back.
    func testButtonsWorkAfterManyTurns() throws {
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        let f = video.frame
        let base = app.coordinate(withNormalizedOffset: .zero)
        let spot = base.withOffset(CGVector(dx: f.minX + f.width * 0.1, dy: f.minY + f.height * 0.55))
        let from = base.withOffset(CGVector(dx: f.midX, dy: f.maxY - 60))
        let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        spot.tap()
        for _ in 0..<4 {
            from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .fast, thenHoldForDuration: 0)
            top.press(forDuration: 0.02, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 200)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 10), "the buttons are gone, upright")
        XCTAssertTrue(wait({ abs(line.frame.width - video.frame.width) < 2 && abs(line.frame.maxY - video.frame.maxY) < 2 }, timeout: 3),
                      "the line has come to rest on the video's edge: \(line.frame) on \(video.frame)")
        spot.tap()
        XCTAssertTrue(wait({ (line.value as? String) == "с кнопками" }, timeout: 3), "a tap shows them")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 8), "and they hide again")
    }

    /// An iPad's video goes back up from full screen in one smooth move: it
    /// first dropped by the height of the clock, then went up (2.57.13).
    func testLeavingFullScreenDoesNotDropTheVideo() throws {
        try XCTSkipUnless(pad, "a phone's screen is turned instead")
        app.terminate()
        app.launchArguments += ["-UITestPlainVideo", "-UITestSlowTurn"]
        app.launch()
        try openPlayer()
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        let base = app.coordinate(withNormalizedOffset: .zero)
        for into in [true, false] {
            let f = video.frame
            let from = base.withOffset(CGVector(dx: f.midX, dy: into ? f.maxY - 60 : f.minY + f.height * 0.3))
            let shots = Shots()
            let taking = DispatchQueue(label: "shots")
            taking.async { while !shots.done { shots.add(XCUIScreen.main.screenshot().image) } }
            from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: into ? -160 : 200)),
                       withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 6)
            shots.done = true
            taking.sync {}
            let middles = shots.images.map { plateAndLine($0).middle }
            let start = middles[0], end = middles[middles.count - 1]
            XCTAssertGreaterThan(abs(end - start), 100, "the video moved")
            let way = end > start ? 1.0 : -1.0
            let wrong = zip(middles.dropFirst(), middles).map { ($0 - $1) * way }.min() ?? 0
            XCTAssertGreaterThan(wrong, -5, "into \(into): the video never goes the other way")
        }
    }

    /// An iPad on its side: the video neither drops as full screen begins
    /// (2.57.14) nor as it is left (2.57.13). Slowed, its top edge moves a
    /// few points from picture to picture.
    func testVideoGrowsWithoutAJump() throws {
        try XCTSkipUnless(pad, "a phone's screen is turned instead")
        app.terminate()
        app.launchArguments += ["-UITestPlainVideo", "-UITestSlowTurn"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        Thread.sleep(forTimeInterval: 2)
        try openPlayer()
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        let base = app.coordinate(withNormalizedOffset: .zero)
        for into in [true, false] {
            let f = video.frame
            let from = base.withOffset(CGVector(dx: f.midX, dy: into ? f.maxY - 60 : f.minY + f.height * 0.3))
            let tops = shootTurn({
                from.press(forDuration: 0.02, thenDragTo: from.withOffset(CGVector(dx: 0, dy: into ? -160 : 200)),
                           withVelocity: .fast, thenHoldForDuration: 0)
                Thread.sleep(forTimeInterval: 5)
            }).compactMap { plateEdges($0)?.top }
            XCTAssertGreaterThan(tops.count, 20, "pictures of the move")
            XCTAssertGreaterThan(abs(tops[tops.count - 1] - tops[0]), 30, "the video moved")
            let jump = zip(tops.dropFirst(), tops).map { abs($0 - $1) }.max() ?? 0
            XCTAssertLessThan(jump, 10, "into \(into): the video moves without a jump")
        }
    }

    /// Full screen left after its buttons have gone: the line comes up on
    /// the video's edge, not where it had stood over the buttons (2.57.14).
    func testLineLeavesFullScreenOnTheEdge() throws {
        try XCTSkipUnless(pad, "looked at upright")
        app.terminate()
        app.launchArguments += ["-UITestPlainVideo", "-UITestSlowTurn"]
        app.launch()
        try openPlayer()
        let line = app.otherElements["player.line"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 40), "the line is under the video")
        XCTAssertTrue(wait({ (line.value as? String) == "видна" }, timeout: 40), "the buttons hide by themselves")
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        let base = app.coordinate(withNormalizedOffset: .zero)
        var f = video.frame
        let up = base.withOffset(CGVector(dx: f.midX, dy: f.maxY - 60))
        up.press(forDuration: 0.02, thenDragTo: up.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .fast, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 7)
        f = video.frame
        base.withOffset(CGVector(dx: f.minX + f.width * 0.1, dy: f.minY + f.height * 0.55)).tap()
        XCTAssertTrue(wait({ (line.value as? String) == "с кнопками" }, timeout: 3), "a tap shows the buttons")
        XCTAssertTrue(wait({ (line.value as? String) == "скрыта" }, timeout: 10), "they go away again")
        Thread.sleep(forTimeInterval: 1)
        let down = base.withOffset(CGVector(dx: f.midX, dy: f.minY + f.height * 0.3))
        let gaps = shootTurn({
            down.press(forDuration: 0.02, thenDragTo: down.withOffset(CGVector(dx: 0, dy: 200)), withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 5)
        }).compactMap { plateEdges($0)?.underLine }
        XCTAssertGreaterThan(gaps.count, 20, "pictures with the line")
        XCTAssertLessThan(gaps.max() ?? 0, 8, "the line keeps to the video's edge")
    }

    /// In points: the top of the plate of -UITestPlainVideo, and how much of
    /// it is seen under the line, if the line is there.
    private func plateEdges(_ image: UIImage) -> (top: Double, underLine: Double?)? {
        let w = Int(app.frame.width), h = Int(app.frame.height)
        var d = [UInt8](repeating: 0, count: w * h * 4)
        guard let c = CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .none
        // Drawn by UIKit, a picture taken sideways stands upright.
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(c)
        image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
        UIGraphicsPopContext()
        // A column in the video's middle.
        let x = Int(Double(w) * 0.33)
        var top: Int?, bottom = 0, line: Int?
        for y in 0..<h {
            let i = (y * w + x) * 4
            let (r, g, b) = (Int(d[i]), Int(d[i + 1]), Int(d[i + 2]))
            if abs(r - 191) < 6, abs(g - 191) < 6, abs(b - 191) < 6 {
                if top == nil { top = y }
                bottom = y
            }
            if abs(r - 128) < 20, abs(g - 158) < 20, abs(b - 242) < 20 { line = y }
        }
        guard let top, bottom - top > 200 else { return nil }
        return (Double(top), line.map { Double(max(bottom - $0, 0)) })
    }

    /// How much of the screen the plate of -UITestPlainVideo takes, and how
    /// much the line's blue part, in points looked at.
    private func plateAndLine(_ image: UIImage) -> PlateAndLine {
        guard let cg = image.cgImage else { return PlateAndLine() }
        let w = cg.width / 2, h = cg.height / 2
        var d = [UInt8](repeating: 0, count: w * h * 4)
        CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var plate = 0.0, line = 0.0, rows = 0.0
        for i in stride(from: 0, to: d.count, by: 4) {
            let r = Int(d[i]), g = Int(d[i + 1]), b = Int(d[i + 2])
            if abs(r - 191) < 6, abs(g - 191) < 6, abs(b - 191) < 6 { plate += 1; rows += Double(i / 4 / w) }
            if abs(r - 128) < 14, abs(g - 158) < 14, abs(b - 242) < 14 { line += 1 }
        }
        return PlateAndLine(plate: plate, line: line, middle: rows / max(plate, 1))
    }

    private struct PlateAndLine { var plate = 0.0, line = 0.0, middle = 0.0 }

    /// Pictures from before the action until after the turn it starts.
    private func shootTurn(_ action: () -> Void) -> [UIImage] {
        let shots = Shots()
        let taking = DispatchQueue(label: "shots")
        taking.async {
            while !shots.done { shots.add(XCUIScreen.main.screenshot().image) }
        }
        action()
        Thread.sleep(forTimeInterval: 1.5)
        shots.done = true
        taking.sync {}
        // The fade settles before the next turn.
        Thread.sleep(forTimeInterval: 5)
        return shots.images
    }

    /// Whether the line is off the video's edge: along most of it there is
    /// picture on both sides (across the video) or on neither (hanging
    /// apart from it). At the edge, one side is picture, the other isn't.
    /// `plate`: only the plain grey plate of -UITestPlainVideo counts as
    /// the video (on an iPad the page under it shows bright covers).
    private func lineOffTheVideo(_ image: UIImage, plate: Bool = false) -> Bool {
        // Only a whole, solid line: a few points of the picture's own
        // colours in a row are not it.
        guard let found = findLine(image, tinted: true), found.length > 300,
              Double(found.points.count) >= Double(found.length) * 0.6 else { return false }
        let (data, w, h) = (found.data, found.width, found.height)
        func picture(_ x: Double, _ y: Double) -> Bool {
            let xi = Int(x), yi = Int(y)
            guard xi >= 0, yi >= 0, xi < w, yi < h else { return false }
            let i = (yi * w + xi) * 4
            if plate { return (0..<3).allSatisfy { abs(Int(data[i + $0]) - 191) < 22 } }
            return Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2]) > 90
        }
        // Looked at well away from the line: as a turn ends, the video
        // may still settle a little after the line is in place.
        let d = Double(w / 10)
        let atEdge = found.points.filter { p in
            picture(p.0 - found.uy * d, p.1 + found.ux * d) != picture(p.0 + found.uy * d, p.1 - found.ux * d)
        }
        return Double(atEdge.count) < Double(found.points.count) * 0.4
    }

    /// Upright, as on YouTube: the comments open in the place under the
    /// video, which stays in sight above them; the cross puts them away.
    func testCommentsOpenUnderTheVideo() throws {
        try openPlayer()
        let comments = app.buttons["player.comments"]
        if !comments.exists { app.swipeUp() }
        XCTAssertTrue(comments.waitForExistence(timeout: 10), "the comments are there")
        if !comments.isHittable { app.swipeUp() }
        comments.tap()
        let bar = app.navigationBars["Комментарии"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the comments open")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(bar.frame.minY, window.width * 9 / 16 * 0.9, "they open under the video, not over it")
        attachScreenshot("comments-under-video")
        bar.buttons.element(boundBy: bar.buttons.count - 1).tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "the cross puts them away")
    }

    /// The speed list opens from its button and goes back into it, upright
    /// and on the side; turned while open it stays by the button, and once
    /// closed the buttons hide as ever.
    func testSpeedListOpensClosesAndTurns() throws {
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let speed = app.buttons["player.speed"].firstMatch
        let fast = app.buttons["1,5×"].firstMatch, usual = app.buttons["Обычная"].firstMatch
        for turn in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = turn
            Thread.sleep(forTimeInterval: 1.5)
            let name = turn == .portrait ? "port" : "land"
            XCTAssertTrue(wait({ self.showControls(speed) }, timeout: 15))
            speed.tap()
            XCTAssertTrue(fast.waitForExistence(timeout: 3), "the list opens")
            Thread.sleep(forTimeInterval: 0.7)
            attachScreenshot("speed-open-\(name)")
            fast.tap()
            XCTAssertTrue(fast.waitForNonExistence(timeout: 3), "a choice closes it")
            attachScreenshot("speed-closed-\(name)")
            XCTAssertTrue(wait({ self.showControls(speed) }, timeout: 15))
            speed.tap()
            XCTAssertTrue(usual.waitForExistence(timeout: 3), "it opens again")
            Thread.sleep(forTimeInterval: 0.7)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12)).tap()
            XCTAssertTrue(usual.waitForNonExistence(timeout: 3), "a tap beside it closes it")
        }
        XCTAssertTrue(wait({ self.showControls(speed) }, timeout: 15))
        speed.tap()
        XCTAssertTrue(usual.waitForExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 4)
        XCTAssertTrue(usual.exists, "open, it stays through a turn")
        attachScreenshot("speed-turned")
        usual.tap()
        XCTAssertTrue(usual.waitForNonExistence(timeout: 3))
        XCTAssertTrue(wait({ !speed.exists }, timeout: 10), "and the buttons hide")
    }

    /// The speed list goes back into the button and leaves nothing on it: an
    /// empty circle of glass lay on «1×» for a second (2.57.11). By a choice
    /// and by a tap beside it, small and full screen.
    func testSpeedListLeavesNoCircle() throws {
        app.terminate()
        app.launchArguments += ["-UITestLightVideo"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let speed = app.buttons["player.speed"].firstMatch, usual = app.buttons["Обычная"].firstMatch
        let play = app.buttons["player.playPause"].firstMatch
        XCTAssertTrue(wait({ self.seen(play)?.label == "Пауза" }, timeout: 40), "the video plays")
        pressWhilePlaying(play, dx: 0.5) // paused, the buttons stay
        for full in [false, true] {
            if full { app.buttons["player.fullScreen"].firstMatch.tap(); Thread.sleep(forTimeInterval: 3) }
            for choice in [true, false] {
                Thread.sleep(forTimeInterval: 1)
                let clean = XCUIScreen.main.screenshot().image
                let f = speed.frame, screen = app.windows.firstMatch.frame.size
                speed.tap()
                XCTAssertTrue(usual.waitForExistence(timeout: 3), "the list opens")
                Thread.sleep(forTimeInterval: 1)
                let row = usual.frame
                let shots = TimedShots()
                let taking = DispatchQueue(label: "shots")
                taking.async { while !shots.done { shots.add(XCUIScreen.main.screenshot().image) } }
                if choice { usual.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: full ? 0.5 : 0.12)).tap() }
                Thread.sleep(forTimeInterval: 1.5)
                shots.done = true
                taking.sync {}
                let all = shots.images
                // From the moment the list is off its place.
                let gone = all.firstIndex { difference($0.1, clean, in: row, screen: screen) < 6 }
                XCTAssertNotNil(gone, "the list closes")
                guard let gone else { continue }
                let after = all[gone...].filter { $0.0.timeIntervalSince(all[gone].0) > 0.4 }
                XCTAssertGreaterThan(after.count, 1, "pictures after it closed")
                let left = after.map { difference($0.1, clean, in: f, screen: screen) }
                let name = "\(full ? "full" : "small")-\(choice ? "choice" : "beside")"
                if let i = left.indices.max(by: { left[$0] < left[$1] }) {
                    let shot = XCTAttachment(image: after[i].1)
                    shot.name = "speed-\(name)"
                    shot.lifetime = .keepAlways
                    add(shot)
                }
                XCTAssertLessThan(left.max() ?? 0, 6, "\(name): something lies on the button: \(left)")
                // A tap beside the list may also have hidden the buttons.
                XCTAssertTrue(wait({ self.showControls(speed, full: full) }, timeout: 10))
            }
        }
    }

    private final class TimedShots: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(Date, UIImage)] = []
        var done = false
        func add(_ i: UIImage) { lock.lock(); list.append((Date(), i)); lock.unlock() }
        var images: [(Date, UIImage)] { lock.lock(); defer { lock.unlock() }; return list }
    }

    /// The greatest difference in brightness, of 255, inside a frame of the
    /// app's window. The pictures of a phone on its side come upright.
    private func difference(_ a: UIImage, _ b: UIImage, in f: CGRect, screen: CGSize) -> Int {
        guard let x = a.cgImage, let y = b.cgImage, x.width == y.width, x.height == y.height else { return 255 }
        let w = x.width, h = x.height
        var r = f
        var k = CGFloat(w) / screen.width
        if (screen.width > screen.height) != (w > h) {
            // Turned to the left or right: the same place either way round.
            r = CGRect(x: screen.height - f.maxY, y: f.minX, width: f.height, height: f.width)
            k = CGFloat(w) / screen.height
        }
        func grey(_ i: CGImage) -> [UInt8] {
            var d = [UInt8](repeating: 0, count: w * h)
            CGContext(data: &d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
            return d
        }
        let p = grey(x), q = grey(y)
        var worst = 0
        for yy in stride(from: max(0, Int(r.minY * k)), to: min(h, Int(r.maxY * k)), by: 2) {
            for xx in stride(from: max(0, Int(r.minX * k)), to: min(w, Int(r.maxX * k)), by: 2) {
                worst = max(worst, abs(Int(p[yy * w + xx]) - Int(q[yy * w + xx])))
            }
        }
        return worst
    }

    /// The buttons come over the picture as it is: nothing darkens it.
    func testButtonsDontDarkenThePicture() throws {
        app.terminate()
        app.launchArguments += ["-UITestLightVideo"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let button = app.buttons["player.fullScreen"].firstMatch
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        XCTAssertTrue(app.buttons["player.skip"].firstMatch.waitForExistence(timeout: 40))
        for full in [false, true] {
            XCTAssertTrue(button.waitForNonExistence(timeout: 12))
            Thread.sleep(forTimeInterval: 0.5)
            let f = video.frame, screen = app.windows.firstMatch.frame.size
            let without = XCUIScreen.main.screenshot().image
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: f.minX + f.width * 0.1, dy: f.minY + f.height * 0.55)).tap()
            XCTAssertTrue(button.waitForExistence(timeout: 2))
            Thread.sleep(forTimeInterval: 0.6)
            // A free spot of the picture, far from every button.
            let spot = CGRect(x: f.minX + f.width * 0.08, y: f.minY + f.height * 0.5, width: 12, height: 12)
            XCTAssertLessThan(difference(XCUIScreen.main.screenshot().image, without, in: spot, screen: screen), 4,
                              full ? "full screen" : "small")
            attachScreenshot("buttons-\(full ? "full" : "small")")
            if !full { button.tap(); Thread.sleep(forTimeInterval: 3) }
        }
    }

    /// Under the finger a button of the player keeps its glass: it used to
    /// grow and turn almost white over a light picture.
    func testPressedButtonKeepsItsGlass() throws {
        app.terminate()
        app.launchArguments += ["-UITestLightVideo"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let full = app.buttons["player.fullScreen"].firstMatch
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        XCTAssertTrue(app.buttons["player.skip"].firstMatch.waitForExistence(timeout: 40))
        for turned in [false, true] {
            if !turned { XCTAssertTrue(full.waitForNonExistence(timeout: 12)) }
            let f = video.frame, screen = app.windows.firstMatch.frame.size
            let base = app.coordinate(withNormalizedOffset: .zero)
            if !full.exists {
                base.withOffset(CGVector(dx: f.minX + f.width * 0.1, dy: f.minY + f.height * 0.55)).tap()
            }
            // Paused first: the buttons stay.
            let play = app.buttons["player.playPause"].firstMatch
            XCTAssertTrue(play.waitForExistence(timeout: 2))
            if !turned { play.tap(); Thread.sleep(forTimeInterval: 1) }
            for (name, r) in [("back", app.buttons["player.back10"].firstMatch.frame), ("play", play.frame)] {
                let rest = XCUIScreen.main.screenshot().image
                var pressed: UIImage?
                let taken = expectation(description: "taken")
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.2) {
                    pressed = XCUIScreen.main.screenshot().image
                    taken.fulfill()
                }
                base.withOffset(CGVector(dx: r.midX, dy: r.midY)).press(forDuration: 2)
                wait(for: [taken], timeout: 10)
                Thread.sleep(forTimeInterval: 0.8)
                // The glass between the icon and the edge.
                let spot = CGRect(x: r.midX - 5, y: r.minY + 4, width: 10, height: r.height * 0.12)
                XCTAssertLessThan(difference(try XCTUnwrap(pressed), rest, in: spot, screen: screen), 6, "\(name), turned \(turned)")
                let shot = XCTAttachment(image: try XCTUnwrap(pressed))
                shot.name = "pressed-\(name)-\(turned ? "full" : "small")"
                shot.lifetime = .keepAlways
                add(shot)
            }
            if !turned {
                // The press on it started the video: paused again.
                play.tap()
                full.tap()
                Thread.sleep(forTimeInterval: 3)
            }
        }
    }

    /// The tab bar is the system's: the finger slides from tab to tab, and
    /// a second tap on the open tab takes it back to its first page.
    func testTabBarIsTheSystems() throws {
        try openTitle()
        app.buttons["tab.feed"].tap()
        XCTAssertTrue(app.buttons["anime.cell"].firstMatch.waitForExistence(timeout: 10), "back on the first page")
        attachScreenshot("bar-feed")
        let (feed, search) = (app.buttons["tab.feed"].frame, app.buttons["tab.catalog"].frame)
        XCTAssertEqual(feed.midY, search.midY, accuracy: 3, "the tabs are in line with the search button")
        app.buttons["tab.library"].tap()
        XCTAssertTrue(wait({ self.app.buttons["tab.library"].isSelected }), "a tap opens the tab")
        app.buttons["tab.library"].press(forDuration: 0.5, thenDragTo: app.buttons["tab.settings"],
                                        withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(wait({ self.app.buttons["tab.settings"].isSelected }), "the finger slid over to another tab")
        attachScreenshot("bar-settings")
        app.buttons["tab.catalog"].tap()
        XCTAssertTrue(app.buttons["Закрыть поиск"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tab.feed"].waitForNonExistence(timeout: 3), "the field takes the tabs' place")
        attachScreenshot("bar-search")
        app.buttons["Закрыть поиск"].tap()
        XCTAssertTrue(waitHittable(app.buttons["tab.feed"]), "the tabs are back")
        attachScreenshot("bar-after-search")
        app.buttons["tab.feed"].tap()
        XCTAssertTrue(wait({ self.app.buttons["tab.feed"].isSelected }))
    }

    /// The AirPlay icon is drawn with the other buttons, so it shrinks with
    /// the video into the small window; the system button that opens the
    /// list is never left behind over the moving card, and on the open
    /// player it lies on the icon, in the row of the speed button.
    func testAirPlayMovesWithTheWindow() throws {
        // An iPad left on its side has the episodes beside the video.
        XCUIDevice.shared.orientation = .portrait
        app.terminate()
        app.launchArguments += ["-UITestSlowMotion"]
        app.launch()
        try openPlayer()
        let airPlay = app.buttons["AirPlay"]
        let speed = app.buttons["player.speed"]
        let video = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        if !airPlay.waitForExistence(timeout: 2) { video.tap() }
        XCTAssertTrue(airPlay.waitForExistence(timeout: 10), "the buttons are on the video")
        // The buttons slide in: compared once they have settled. The spot
        // that opens the list may sit a few points off the 44 pt icon.
        let settled = Date().addingTimeInterval(3)
        while speed.exists, abs(airPlay.frame.midY - speed.frame.midY) > 6, Date() < settled { usleep(100_000) }
        // Playing, the buttons hide by themselves between two checks:
        // paused, they stay.
        let play = app.buttons["player.playPause"]
        XCTAssertTrue(wait({
            if !play.exists { video.tap() } else if play.label == "Пауза" { play.tap() }
            return play.exists && play.label == "Смотреть"
        }, timeout: 20), "the video is paused")
        XCTAssertTrue(speed.waitForExistence(timeout: 5), "the speed button is on the video")
        XCTAssertEqual(airPlay.frame.midY, speed.frame.midY, accuracy: 6, "AirPlay is in the row of the speed button")
        let lower = playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        video.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0)
        var moving = 0, leftBehind = 0
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            guard let tree = try? app.snapshot(),
                  let card = find(tree, id: "player.mini")?.frame else { continue }
            if card.width < app.frame.width * 0.45 { break }
            guard card.width < app.frame.width - 4 else { continue }
            moving += 1
            if moving == 2 || moving == 6 { attachScreenshot("airplay-down-\(moving)") }
            if find(tree, label: "AirPlay") != nil { leftBehind += 1 }
        }
        XCTAssertGreaterThan(moving, 1, "frames in the middle of the move were read")
        XCTAssertEqual(leftBehind, 0, "the system button is not over the moving card")
        let mini = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(wait({ self.isSmall(mini) }, timeout: 15), "the player shrank into the small window")
        XCTAssertFalse(airPlay.exists, "no AirPlay button over the small window")
        attachScreenshot("airplay-mini")
        mini.tap()
        XCTAssertTrue(wait({ mini.frame.width >= self.app.frame.width - 4 }, timeout: 15), "the player opened again")
        if !airPlay.waitForExistence(timeout: 2) { video.tap() }
        XCTAssertTrue(airPlay.waitForExistence(timeout: 10), "the buttons are back on the video")
        XCTAssertEqual(airPlay.frame.midY, speed.frame.midY, accuracy: 2, "AirPlay is back in its place")
        attachScreenshot("airplay-open")
    }

    /// Reads the screen until the move ends: in how many frames the line was
    /// on the card's lower edge, in how many it was somewhere else, and
    /// whether it was missing in the middle of the frames it was shown in
    /// (it may be missing only where it has faded out: late on the way down,
    /// early on the way up).
    private func middleFrames(small: Bool) -> (onEdge: Int, apart: Int, back: Bool) {
        var onEdge = 0, apart = 0
        var seen: [Bool] = []
        var last: CGFloat = -1, first: CGFloat = -1
        var still = Date()
        let end = Date().addingTimeInterval(15)
        while Date() < end {
            guard let tree = try? app.snapshot(),
                  let card = find(tree, id: "player.mini")?.frame else { continue }
            if first < 0 { first = card.width }
            // The same size for a second once it has started: the move is
            // over (the slow spring barely moves just after the finger lifts).
            if abs(card.width - last) >= 0.5 { still = Date() }
            if abs(card.width - first) >= 0.5, Date().timeIntervalSince(still) > 1 { break }
            last = card.width
            guard card.width < app.frame.width - 4 else { continue }
            if seen.count == 2 { attachScreenshot(small ? "line-down" : "line-up") }
            guard let line = find(tree, label: "Перемотка")?.frame else { seen.append(false); continue }
            seen.append(true)
            if abs(line.maxY - card.maxY) < 3 && abs(line.width - card.width) < 3 {
                onEdge += 1
            } else {
                apart += 1
                print("apart: card \(card), line \(line)")
            }
        }
        XCTAssertEqual(small, last < app.frame.width * 0.7, "the move ended where it should")
        print("line in frames: \(seen.map { $0 ? "+" : "-" }.joined())")
        let order = small ? seen : seen.reversed()
        let back = order.drop(while: { $0 }).contains(true)
        return (onEdge, apart, back)
    }

    private func find(_ e: XCUIElementSnapshot, id: String? = nil, label: String? = nil) -> XCUIElementSnapshot? {
        if let id, e.identifier == id { return e }
        if let label, e.label == label { return e }
        for c in e.children { if let f = find(c, id: id, label: label) { return f } }
        return nil
    }

    /// The title under the video leads to its page, in the tab the player was
    /// opened from, and never opens the same page twice.
    func testPlayerTitleOpensItsPage() throws {
        try openPlayer()
        app.buttons["player.title"].tap()
        let mini = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(wait({ self.isSmall(mini) }), "the player shrank into the small window")
        XCTAssertTrue(waitHittable(titleMenu), "the title's page is under it")
        attachScreenshot("title-from-player")
        tapBack()
        XCTAssertTrue(waitGone(titleMenu), "the page was there once")
        XCTAssertTrue(waitHittable(firstCell), "back in the feed")
        mini.tap()
        XCTAssertTrue(wait({ !self.isSmall(mini) }), "the player opened again")
        app.buttons["player.title"].tap()
        XCTAssertTrue(waitHittable(titleMenu), "the page opens over the feed")
        tapBack()
        XCTAssertTrue(waitGone(titleMenu), "and closes into it")
    }

    func testPlayerTitleOpensItsPageFromDownloads() throws {
        openDownloads(["-UITestSaved", "YES"])
        let first = app.buttons[saved[0]]
        XCTAssertTrue(waitHittable(first), "the saved episode is there")
        first.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
        XCTAssertTrue(waitHittable(app.buttons["player.title"]), "the title can be pressed")
        app.buttons["player.title"].tap()
        XCTAssertTrue(waitHittable(titleMenu), "the title's page opened")
        attachScreenshot("title-from-downloads")
        tapBack()
        XCTAssertTrue(waitGone(titleMenu), "it closes")
        XCTAssertTrue(app.buttons[saved[1]].waitForExistence(timeout: 5), "back in the downloads")
    }

    private var firstSeason: XCUIElement { app.buttons["season.1--black-clover-anime"] }
    private func onPage(_ title: String) -> Bool {
        titleMenu.isHittable && app.staticTexts.matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex.contains { $0.isHittable }
    }

    /// Another season picked on a title's page opens as a page of its own, not
    /// in a window over it.
    func testSeasonOpensAsAPage() throws {
        try openTitle(named: "Чёрный клевер 2")
        let seasons = app.buttons["title.seasons"]
        XCTAssertTrue(waitHittable(seasons, timeout: 10), "the title has seasons")
        seasons.tap()
        XCTAssertTrue(waitHittable(firstSeason), "the list of seasons is open")
        attachScreenshot("seasons-list")
        firstSeason.tap()
        XCTAssertTrue(waitGone(firstSeason), "the list closed")
        XCTAssertTrue(wait({ self.onPage("Чёрный клевер") }), "the season's page is open")
        XCTAssertFalse(app.buttons["Закрыть"].exists, "not in a window")
        XCTAssertTrue(waitHittable(app.buttons["tab.feed"]), "the tab bar is there, as on any page")
        attachScreenshot("season-page")
        tapBack()
        XCTAssertTrue(wait({ self.onPage("Чёрный клевер 2") }), "back on the first title")
    }

    func testSeasonFromPlayerOpensAsAPage() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        // On an iPad held sideways the seasons are in the column by the video.
        for side in pad ? [UIDeviceOrientation.portrait, .landscapeLeft] : [.portrait] {
            app.terminate()
            app.launch()
            XCUIDevice.shared.orientation = side
            try openTitle(named: "Чёрный клевер 2")
            let row = app.buttons.matching(identifier: "episode.row").firstMatch
            XCTAssertTrue(waitHittable(row), "the first episode can be pressed")
            row.tap()
            XCTAssertTrue(waitHittable(app.buttons["player.seasons"], timeout: 15), "the player shows the seasons")
            app.buttons["player.seasons"].tap()
            XCTAssertTrue(waitHittable(firstSeason), "the list of seasons is open")
            firstSeason.tap()
            let mini = app.descendants(matching: .any)["player.mini"]
            XCTAssertTrue(wait({ self.isSmall(mini) }), "the player shrank into the small window")
            XCTAssertTrue(wait({ self.onPage("Чёрный клевер") }), "the season's page is open")
            attachScreenshot("season-from-player-\(side.rawValue)")
            tapBack()
            XCTAssertTrue(wait({ self.onPage("Чёрный клевер 2") }), "back on the first title")
        }
    }

    /// The big button over the video: one press pauses and it stays paused,
    /// pressed in the middle or near its edge, also right after a jump.
    func testPauseButtonOnOpenPlayer() throws {
        try openPlayer()
        let button = app.buttons["player.playPause"].firstMatch
        XCTAssertTrue(wait({ self.seen(button)?.label == "Пауза" }, timeout: 30), "the video plays")
        for dx in [0.5, 0.12, 0.88] {
            pressWhilePlaying(button, dx: dx)
            XCTAssertTrue(wait({ self.seen(button)?.label == "Смотреть" }), "paused by a press at \(dx)")
            Thread.sleep(forTimeInterval: 3)
            XCTAssertEqual(seen(button)?.label, "Смотреть", "it stays paused")
            press(button, dx: dx)
            XCTAssertTrue(wait({ self.seen(button)?.label == "Пауза" }), "plays again by a press at \(dx)")
        }
        attachScreenshot("pause-open")
    }

    /// Top right over the video, right to left: speed, subtitles, AirPlay.
    func testSpeedAndSubtitlesButtons() throws {
        try openPlayer()
        let speed = app.buttons["player.speed"].firstMatch
        let subs = app.buttons["player.subtitles"].firstMatch
        var shot: (speed: CGRect, subs: CGRect)?
        XCTAssertTrue(wait({
            guard self.showControls(speed), let a = try? speed.snapshot(), let b = try? subs.snapshot() else { return false }
            shot = (a.frame, b.frame)
            return true
        }, timeout: 30), "both buttons are on the video")
        attachScreenshot("speed-subtitles")
        let f = try XCTUnwrap(shot)
        XCTAssertGreaterThan(f.speed.minX, f.subs.maxX - 1, "speed is the rightmost one")
        XCTAssertEqual(f.speed.midY, f.subs.midY, accuracy: 2, "in one row")
        XCTAssertGreaterThanOrEqual(f.subs.height, pad ? 42 : 37, "bigger on an iPad, a little on a phone")
        XCTAssertEqual(speed.label, "Скорость")
        // The speed list opens from it and shows the speed on the button.
        speed.tap()
        let fast = app.buttons["1,5×"].exists ? app.buttons["1,5×"] : app.buttons["1.5×"]
        XCTAssertTrue(fast.waitForExistence(timeout: 3), "the speed list opened")
        attachScreenshot("speed-list")
        fast.tap()
        XCTAssertTrue(wait({ self.showControls(speed) && ["1,5×", "1.5×"].contains(self.seen(speed)?.value as? String ?? "") },
                           timeout: 10), "the button shows the new speed")
        attachScreenshot("speed-1.5")
        let wide = try XCTUnwrap(seen(speed)?.frame)
        XCTAssertGreaterThan(wide.width, wide.height + 8, "«1,5×» has room at its sides")
    }

    /// A tap on the video shows the buttons, and a double tap goes 10 s
    /// ahead and leaves them hidden. (How fast they show is measured in
    /// the app: the test's own waits are longer than the tap delay.)
    func testTapShowsButtonsDoubleTapSeeks() throws {
        try openPlayer()
        let play = app.buttons["player.playPause"].firstMatch
        XCTAssertTrue(wait({ self.showControls(play) }, timeout: 30), "the video plays")
        for _ in 0..<2 {
            XCTAssertTrue(wait({ !play.exists }, timeout: 20), "the buttons hide by themselves")
            playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12)).tap()
            XCTAssertTrue(play.waitForExistence(timeout: 2), "a tap shows them")
        }
        attachScreenshot("buttons-on-tap")
        // From hidden, the first tap of two brings them, the second hides.
        XCTAssertTrue(wait({ !play.exists }, timeout: 10), "hidden before the double tap")
        playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.12)).doubleTap()
        XCTAssertTrue(waitGone(play, timeout: 2), "a double tap leaves them hidden")
        for _ in 0..<8 {
            XCTAssertFalse(play.exists, "a double tap leaves them hidden")
            Thread.sleep(forTimeInterval: 0.25)
        }
        // Paused, the buttons stay and the time stands still.
        pressWhilePlaying(play, dx: 0.5)
        let time = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' / '")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 3), "the time is shown")
        let before = try XCTUnwrap(seconds(time))
        playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.12)).doubleTap()
        XCTAssertTrue(waitGone(play), "the double tap hid the buttons")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(play.exists, "and they don't come back by themselves")
        playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.12)).tap()
        XCTAssertTrue(wait({ (self.seconds(time) ?? 0) >= before + 9 }, timeout: 3), "a tap brings them: 10 s ahead")
    }

    /// The buttons over the video are the same size in full screen and out
    /// of it: only the gaps between them grow.
    func testButtonsKeepTheirSizeInFullScreen() throws {
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let play = app.buttons["player.playPause"].firstMatch
        let full = app.buttons["player.fullScreen"].firstMatch
        XCTAssertTrue(wait({ self.seen(play)?.label == "Пауза" }, timeout: 40), "the video plays")
        // All three read at once from one picture of the screen: the buttons
        // can hide between two questions.
        func sizes(_ inFull: Bool) -> [CGSize]? {
            guard showControls(play, full: inFull), let tree = try? app.snapshot() else { return nil }
            var found: [String: CGSize] = [:]
            func walk(_ e: XCUIElementSnapshot) {
                if ["player.back10", "player.playPause", "player.forward10"].contains(e.identifier) {
                    found[e.identifier] = e.frame.size
                }
                e.children.forEach(walk)
            }
            walk(tree)
            guard found.count == 3 else { return nil }
            return [found["player.back10"]!, found["player.playPause"]!, found["player.forward10"]!]
        }
        var upright: [CGSize]?
        XCTAssertTrue(wait({ upright = sizes(false); return upright != nil }, timeout: 15), "the buttons are on")
        attachScreenshot("sizes-portrait")
        for (step, inFull) in [("full screen", true), ("out of it", false)] {
            pressWhilePlaying(full, dx: 0.5, full: !inFull)
            Thread.sleep(forTimeInterval: 2)
            var now: [CGSize]?
            XCTAssertTrue(wait({ now = sizes(inFull); return now != nil }, timeout: 15), "\(step): the buttons are on")
            if inFull { attachScreenshot("sizes-full") }
            XCTAssertEqual(now, upright, "\(step): the same sizes")
        }
    }

    /// Taps by the video's edge, as in YouTube: every button goes, the line
    /// stays, «+10» grows with each tap; the buttons come only by a tap.
    /// Upright and in full screen.
    func testEdgeTapsCountAndHideButtons() throws {
        app.terminate()
        app.launchArguments += ["-UITestSlowTaps"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let play = app.buttons["player.playPause"].firstMatch
        let full = app.buttons["player.fullScreen"].firstMatch
        let mark = app.staticTexts["player.tapSeek"].firstMatch
        let line = app.otherElements["player.line"].firstMatch
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        XCTAssertTrue(wait({ self.showControls(play) }, timeout: 30), "the video plays")
        let time = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' / '")).firstMatch
        XCTAssertTrue(wait({ self.showControls(time) }, timeout: 40), "it has loaded")
        func edge(_ dx: CGFloat) -> XCUICoordinate { video.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.3)) }
        for name in ["portrait", "full"] {
            if name == "full" {
                XCTAssertTrue(wait({ self.showControls(full) }, timeout: 10))
                full.tap()
                Thread.sleep(forTimeInterval: 2)
            }
            XCTAssertTrue(wait({ self.showControls(play) }, timeout: 10), "\(name): the buttons are on")
            attachScreenshot("taps-\(name)-before")
            edge(0.9).doubleTap()
            XCTAssertTrue(wait({ !play.exists && !full.exists }, timeout: 1.5), "\(name): the buttons went at once")
            XCTAssertEqual(mark.label, "+10")
            XCTAssertNotEqual(line.value as? String, "скрыта", "\(name): the line stays")
            attachScreenshot("taps-\(name)-10")
            for n in 2...4 {
                edge(0.9).tap()
                XCTAssertTrue(wait({ mark.exists && mark.label == "+\(n * 10)" }, timeout: 2), "\(name): +\(n * 10)")
                XCTAssertFalse(play.exists, "\(name): still no buttons")
                if n == 3 { attachScreenshot("taps-\(name)-30") }
            }
            // The other side counts anew.
            edge(0.1).tap()
            XCTAssertTrue(wait({ mark.exists && mark.label == "−10" }, timeout: 2), "\(name): −10")
            edge(0.1).tap()
            XCTAssertTrue(wait({ mark.exists && mark.label == "−20" }, timeout: 2), "\(name): −20")
            attachScreenshot("taps-\(name)-back")
            XCTAssertTrue(waitGone(mark, timeout: 10), "\(name): the count went away")
            for _ in 0..<6 {
                XCTAssertFalse(play.exists, "\(name): the buttons don't come by themselves")
                Thread.sleep(forTimeInterval: 0.3)
            }
            if name == "full" { XCTAssertEqual(line.value as? String, "скрыта", "the line went too") }
            attachScreenshot("taps-\(name)-after")
            edge(0.9).tap()
            XCTAssertTrue(play.waitForExistence(timeout: 2), "\(name): a tap brings them")
        }
    }

    /// By the edge too a tap shows the buttons at once, without waiting for a
    /// second one; that one hides them and leaves the line with «+10».
    func testEdgeTapShowsButtonsAtOnce() throws {
        app.terminate()
        // Two seconds for the second tap: a wait for it can't be missed.
        app.launchArguments += ["-UITestSlowTaps", "-UITestSlowPair"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let play = app.buttons["player.playPause"].firstMatch
        let full = app.buttons["player.fullScreen"].firstMatch
        let mark = app.staticTexts["player.tapSeek"].firstMatch
        let line = app.otherElements["player.line"].firstMatch
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        XCTAssertTrue(wait({ self.showControls(play) }, timeout: 30), "the video plays")
        let time = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' / '")).firstMatch
        XCTAssertTrue(wait({ self.showControls(time) }, timeout: 40), "it has loaded")
        for name in ["portrait", "full"] {
            if name == "full" {
                // A tap while the count is on would seek.
                XCTAssertTrue(waitGone(mark, timeout: 10))
                XCTAssertTrue(wait({ self.showControls(full) }, timeout: 10))
                full.tap()
                Thread.sleep(forTimeInterval: 2)
            }
            for (dx, count) in [(0.9, "+10"), (0.1, "−10")] {
                XCTAssertTrue(wait({ !play.exists && !mark.exists }, timeout: 20), "\(name): the buttons are hidden")
                Thread.sleep(forTimeInterval: 2.2)
                let edge = video.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.3))
                edge.tap()
                XCTAssertTrue(play.waitForExistence(timeout: 0.7), "\(name): one tap shows them at once")
                attachScreenshot("once-\(name)\(count)-1")
                edge.tap()
                XCTAssertTrue(wait({ !play.exists && mark.exists }, timeout: 1.5), "\(name): the second hides them")
                XCTAssertEqual(mark.label, count)
                XCTAssertNotEqual(line.value as? String, "скрыта", "\(name): the line stays")
                attachScreenshot("once-\(name)\(count)-2")
            }
        }
    }

    /// The player's time label as seconds: «1:05 / 24:00» is 65.
    private func seconds(_ label: XCUIElement) -> Int? {
        guard label.exists, let now = label.label.components(separatedBy: " / ").first else { return nil }
        return now.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    /// Full screen and back by the button; an iPad held sideways too.
    func testFullScreenButton() throws {
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        for side in pad ? [UIDeviceOrientation.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            Thread.sleep(forTimeInterval: 1.5)
            let button = app.buttons["player.fullScreen"].firstMatch
            for (label, full) in [("Во весь экран", false), ("Свернуть", true)] {
                XCTAssertTrue(wait({ self.seen(button, full: full)?.label == label }, timeout: 30), "the button offers «\(label)»")
                pressWhilePlaying(button, dx: 0.5, full: full)
                XCTAssertTrue(wait({ self.seen(button, full: !full).map { $0.label != label } ?? false }, timeout: 10), "«\(label)» worked")
                attachScreenshot("full-\(side.rawValue)-\(label)")
            }
        }
    }

    /// «Skip» stands to the left of the full-screen button, as tall as it is,
    /// and lies on nothing: upright, sideways on an iPad, and in full screen. (The test episode
    /// has an ending marked from 0:05.)
    func testSkipButtonBesideFullScreen() throws {
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let full = app.buttons["player.fullScreen"].firstMatch
        let skip = app.buttons["player.skip"].firstMatch
        XCTAssertTrue(skip.waitForExistence(timeout: 30), "the skip button is shown")
        func check(_ name: String, full inFull: Bool) {
            var f: XCUIElementSnapshot?
            var s: XCUIElementSnapshot?
            var others: [String: CGRect] = [:]
            XCTAssertTrue(wait({
                f = self.seen(full, full: inFull); s = try? skip.snapshot()
                for id in ["player.back10", "player.time"] {
                    others[id] = (try? self.app.descendants(matching: .any)[id].firstMatch.snapshot())?.frame
                }
                return f != nil && s != nil && others.count == 2
            }, timeout: 15), "both are on screen (\(name))")
            guard let a = s?.frame, let b = f?.frame else { return }
            XCTAssertLessThanOrEqual(a.maxX, b.minX, "skip is to the left of full screen (\(name))")
            XCTAssertLessThan(b.minX - a.maxX, 20, "right beside it (\(name))")
            XCTAssertEqual(a.midY, b.midY, accuracy: 1.5, "in one row (\(name))")
            for (id, o) in others {
                XCTAssertFalse(a.intersects(o), "skip lies on \(id) (\(name)): \(a), \(o)")
            }
            XCTAssertEqual(a.height, b.height, accuracy: 1.5, "as tall as the button (\(name))")
            Thread.sleep(forTimeInterval: 1) // the picture settles after a turn
            attachScreenshot("skip-\(name)")
            // The rest hidden, it stands in the corner.
            XCTAssertTrue(wait({ !full.exists }, timeout: 15), "the buttons hide (\(name))")
            Thread.sleep(forTimeInterval: 0.5)
            let alone = skip.frame
            XCTAssertEqual(alone.maxX, b.maxX, accuracy: 1.5, "in the corner (\(name))")
            XCTAssertEqual(alone.midY, b.midY, accuracy: 1.5, "at the same height (\(name))")
            attachScreenshot("skip-\(name)-alone")
        }
        for side in pad ? [UIDeviceOrientation.portrait, .landscapeLeft] : [.portrait] {
            XCUIDevice.shared.orientation = side
            Thread.sleep(forTimeInterval: 1.5)
            check("\(side.rawValue)", full: false)
            pressWhilePlaying(full, dx: 0.5)
            XCTAssertTrue(wait({ self.seen(full, full: true)?.label == "Свернуть" }, timeout: 10), "full screen")
            check("\(side.rawValue)-full", full: true)
            pressWhilePlaying(full, dx: 0.5, full: true)
            XCTAssertTrue(wait({ self.seen(full)?.label == "Во весь экран" }, timeout: 10), "back from full screen")
        }
    }

    /// As the buttons come and go over a light picture, their glass is never
    /// darker against it than while they stand: the shade over the video
    /// left together with them, and dark plates showed under them (2.57.10).
    func testNoDarkPlatesUnderTheButtonsAsTheyFade() throws {
        app.terminate()
        app.launchArguments += ["-UITestLightVideo", "-UITestSlowFade"]
        app.launch()
        try openPlayer()
        defer { XCUIDevice.shared.orientation = .portrait }
        let video = app.descendants(matching: .any)["player.video"].firstMatch
        let button = app.buttons["player.fullScreen"].firstMatch
        XCTAssertTrue(app.buttons["player.skip"].firstMatch.waitForExistence(timeout: 40))
        func tapVideo() {
            let f = video.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: f.minX + f.width * 0.1, dy: f.minY + f.height * 0.55)).tap()
        }
        func check(_ name: String, full: Bool) {
            XCTAssertTrue(button.waitForNonExistence(timeout: 12))
            Thread.sleep(forTimeInterval: 2.5)
            let f = video.frame
            let middle = full ? nil : CGPoint(x: f.midX, y: f.midY)
            var standing = 0
            let pictures = shootTurn {
                tapVideo(); Thread.sleep(forTimeInterval: 2.8)
                standing = platesDarkness(XCUIScreen.main.screenshot().image, at: middle)
                tapVideo(); Thread.sleep(forTimeInterval: 1.5)
            }
            let dark = pictures.map { platesDarkness($0, at: middle) }
            XCTAssertGreaterThan(pictures.count, 10, "pictures of the fade")
            let worst = dark.indices.max { dark[$0] < dark[$1] } ?? 0
            let shot = XCTAttachment(image: pictures[worst])
            shot.name = "plates-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertLessThanOrEqual(dark[worst], standing + 4, "\(name): darker as they fade: \(dark)")
        }
        check("small", full: false)
        tapVideo(); Thread.sleep(forTimeInterval: 2.3); button.tap(); Thread.sleep(forTimeInterval: 3)
        check("full", full: true)
    }

    /// How much darker the pause button's glass is than the picture beside
    /// it, of 255. The same however the picture is turned.
    private func platesDarkness(_ image: UIImage, at middle: CGPoint?) -> Int {
        guard let cg = image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h)
        CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
            .draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let m = middle.map { CGPoint(x: $0.x * image.scale, y: $0.y * image.scale) } ?? CGPoint(x: w / 2, y: h / 2)
        func around(_ d: CGFloat) -> [Int] {
            [(d, 0), (-d, 0), (0, d), (0, -d)].map { dx, dy in
                Int(data[Int(m.y + dy * image.scale) * w + Int(m.x + dx * image.scale)])
            }
        }
        return around(50).max()! - around(22).min()!
    }

    /// The controls hide by themselves: a tap beside them brings them back.
    private func showControls(_ button: XCUIElement, full: Bool = false) -> Bool {
        if button.exists { return true }
        playerScreen.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: full ? 0.45 : 0.12)).tap()
        return button.waitForExistence(timeout: 2)
    }

    /// The button as it is now, read at once: it can hide between two questions.
    private func seen(_ button: XCUIElement, full: Bool = false) -> XCUIElementSnapshot? {
        showControls(button, full: full) ? try? button.snapshot() : nil
    }

    private func press(_ button: XCUIElement, dx: Double, full: Bool = false) {
        // While the video is still loading the controls come back on their own;
        // a tap at that very moment puts them away again, so one may not do.
        var now: XCUIElementSnapshot?
        _ = wait({ now = self.seen(button, full: full); return now != nil }, timeout: 15)
        guard let f = now?.frame else { return XCTFail("the button is not on screen") }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: f.minX + f.width * dx, dy: f.midY)).tap()
    }

    /// While the video plays the controls go 3 s after the last touch, and a
    /// press at that very moment lands on the video, which only brings them
    /// back. So they are let go first and pressed as soon as they are back.
    private func pressWhilePlaying(_ button: XCUIElement, dx: Double, full: Bool = false) {
        _ = button.waitForNonExistence(timeout: 6)
        press(button, dx: dx, full: full)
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
        // An iPad may go on calling the app foreground while it plays in picture in picture.
        let left = app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended
        XCTAssertTrue(left || pad)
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

    /// Held down, a card of «Продолжить просмотр» offers «Убрать» under it;
    /// letting go opens nothing.
    func testRemoveFromContinueIsUnderTheCard() throws {
        let cards = app.buttons.matching(identifier: "continue.card")
        if !cards.firstMatch.waitForExistence(timeout: 5) {
            try openPlayer()
            let button = app.buttons["player.playPause"].firstMatch
            XCTAssertTrue(wait({ self.seen(button)?.label == "Пауза" }, timeout: 30), "the video plays")
            Thread.sleep(forTimeInterval: 2)
            press(button, dx: 0.5)
            app.terminate()
            app.launch()
            XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 20), "the title is there to continue")
        }
        let card = cards.firstMatch, label = card.label, count = cards.count
        XCTAssertTrue(waitHittable(card), "the card can be pressed")
        let place = card.frame
        card.press(forDuration: 0.9)
        let remove = app.buttons["Убрать"].firstMatch
        XCTAssertTrue(waitHittable(remove), "«Убрать» is offered")
        XCTAssertFalse(playerScreen.exists, "the episode was not opened")
        XCTAssertGreaterThanOrEqual(remove.frame.minY, place.maxY - 2, "it is under the card")
        attachScreenshot("remove")
        remove.tap()
        XCTAssertTrue(wait({ cards.count < count || cards.firstMatch.label != label }), "the card went away")
    }

    /// What the widget draws in the Dynamic Island, not only that it was asked to.
    func testIslandIsDrawn() throws {
        try XCTSkipIf(pad, "an iPad has no island")
        // The cover from the shared folder, then the one inside the activity.
        for noFile in ["NO", "YES"] { try checkIsland(noFile: noFile) }
    }

    private func checkIsland(noFile: String) throws {
        app.terminate()
        app.launchArguments = ["-UITestFixtures", "-UITestLive", "YES", "-UITestNoFile", noFile]
        app.launch()
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
        XCUIDevice.shared.press(.home)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let percent = springboard.staticTexts["42"].firstMatch
        let drawn = percent.waitForExistence(timeout: 15)
        attachScreenshot("island")
        if !drawn { print(springboard.debugDescription) }
        XCTAssertTrue(drawn, "the percent is in the island")
        XCTAssertLessThan(percent.frame.maxY, 60, "at the top of the screen")
        XCTAssertTrue(wait({ self.greenInIsland() }), "the cover is in the island (no file: \(noFile))")
    }

    /// The test's cover is plain green; nothing else up there is.
    private func greenInIsland() -> Bool {
        guard let all = XCUIScreen.main.screenshot().image.cgImage,
              let top = all.cropping(to: CGRect(x: all.width / 4, y: 0, width: all.width / 4, height: all.height / 16)) else { return false }
        var px = [UInt8](repeating: 0, count: top.width * top.height * 4)
        let c = CGContext(data: &px, width: top.width, height: top.height, bitsPerComponent: 8, bytesPerRow: top.width * 4,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        c?.draw(top, in: CGRect(x: 0, y: 0, width: top.width, height: top.height))
        let green = stride(from: 0, to: px.count, by: 4).filter { px[$0 + 1] > 150 && px[$0] < 110 && px[$0 + 2] < 130 }.count
        return green > 500
    }

    // MARK: «Удалять просмотренные серии»

    /// The two saved episodes of «-UITestSaved» (half a minute each).
    private let saved = ["download.143259", "download.146857"]

    private func openDownloads(_ arguments: [String]) {
        app.terminate()
        // The simulator's own Drive folder stays out: marks written there by
        // an earlier run would delete the saved episodes before the test.
        let sync = arguments.contains("-syncEnabled") ? [] : ["-syncEnabled", "<false/>"]
        // Half an hour in the app, a few seconds here.
        let delay = arguments.contains("-UITestDeleteDelay") ? [] : ["-UITestDeleteDelay", "3"]
        app.launchArguments = ["-UITestFixtures", "-deleteWatchedDownloads", "YES", "-autoNext", "YES"] + sync + delay + arguments
        app.launch()
        let tab = app.buttons["tab.downloads"]
        XCTAssertTrue(waitHittable(tab, timeout: 20), "the tab can be pressed")
        tab.tap()
    }

    /// A saved episode seen to the end goes once the next one opens, the
    /// next one once the player is closed.
    func testWatchedDownloadIsDeleted() throws {
        openDownloads(["-UITestSaved", "YES"])
        let first = app.buttons[saved[0]], second = app.buttons[saved[1]]
        XCTAssertTrue(waitHittable(first), "the saved episode is there")
        attachScreenshot("saved")
        first.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
        shrink()
        XCTAssertTrue(first.waitForNonExistence(timeout: 60), "seen to the end, it is gone with the next one open")
        XCTAssertTrue(second.exists, "the one playing now stays")
        attachScreenshot("next")
        // Its last twenty seconds count as watched.
        Thread.sleep(forTimeInterval: 15)
        XCTAssertTrue(second.exists, "watched, but still in the player")
        let window = app.descendants(matching: .any)["player.mini"].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.maxX - 22, dy: window.minY + 22)).tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 10), "gone with the player closed")
        attachScreenshot("closed")
    }

    /// Watched, the file waits its time; the mark taken off before that,
    /// it stays.
    func testWatchedDownloadWaitsAndStaysWhenUnmarked() throws {
        openDownloads(["-UITestSaved", "YES", "-UITestDeleteDelay", "25"])
        let first = app.buttons[saved[0]]
        XCTAssertTrue(waitHittable(first), "the saved episode is there")
        first.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
        let unmark = app.buttons["Просмотрено, снять отметку"]
        XCTAssertTrue(unmark.waitForExistence(timeout: 30), "it counts as watched")
        unmark.tap()
        XCTAssertTrue(app.buttons["Отметить просмотренной"].waitForExistence(timeout: 5), "the mark is off")
        shrink()
        let window = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the small window is there")
        let f = window.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.maxX - 22, dy: f.minY + 22)).tap()
        Thread.sleep(forTimeInterval: 30)
        XCTAssertTrue(first.exists, "unmarked in time, the file stays")
        attachScreenshot("kept")
    }

    /// The app is closed for good in the ending: the file goes at the next start.
    func testWatchedDownloadIsDeletedAfterRestart() throws {
        openDownloads(["-UITestSaved", "YES"])
        let first = app.buttons[saved[0]]
        XCTAssertTrue(waitHittable(first), "the saved episode is there")
        first.tap()
        XCTAssertTrue(playerScreen.waitForExistence(timeout: 10), "the player screen is shown")
        XCTAssertTrue(app.buttons["Просмотрено, снять отметку"].waitForExistence(timeout: 30), "it counts as watched")
        // As the user closes it: left first, then swept away.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended || pad, "the app is left")
        openDownloads([])
        XCTAssertTrue(app.buttons[saved[1]].waitForExistence(timeout: 10), "the other one is still saved")
        XCTAssertTrue(first.waitForNonExistence(timeout: 10), "the watched one is gone")
    }

    /// Marked watched on another device: its mark comes through the common folder.
    func testDownloadWatchedElsewhereIsDeleted() throws {
        let cloud = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)")
        let folder = cloud.appendingPathComponent("AnimeLib/Progress")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cloud) }
        openDownloads(["-UITestSaved", "YES", "-syncEnabled", "YES", "-syncPlace", "cloud", "-UITestCloudFolder", cloud.path])
        let first = app.buttons[saved[0]], second = app.buttons[saved[1]]
        XCTAssertTrue(first.waitForExistence(timeout: 10) && second.exists, "both are saved")
        let file = #"{"version":1,"device":"TEST","titles":[],"marks":{"watched":{"143259":\#(Date().timeIntervalSince1970)},"unwatched":{}}}"#
        try Data(file.utf8).write(to: folder.appendingPathComponent("TEST.json"))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended || pad, "the app is left")
        app.activate()
        XCTAssertTrue(first.waitForNonExistence(timeout: 15), "the episode watched elsewhere is gone")
        XCTAssertTrue(second.exists, "the other one stays")
        attachScreenshot("elsewhere")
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

    /// By the screen: the test's own process calls itself an iPhone on an iPad.
    private var pad: Bool { min(app.frame.width, app.frame.height) > 600 }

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

    private func openTitle(named name: String? = nil, episodes: Bool = true) throws {
        XCTAssertTrue(firstCell.waitForExistence(timeout: 20), "the feed shows titles")
        let cells = app.buttons.matching(identifier: "anime.cell")
        let cell = (0..<min(cells.count, 12)).map { cells.element(boundBy: $0) }.first { $0.isHittable && (name == nil || $0.label.contains(name!)) } ?? firstCell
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
