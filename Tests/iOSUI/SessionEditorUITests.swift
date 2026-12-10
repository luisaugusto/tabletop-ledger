import XCTest

@MainActor
final class SessionEditorUITests: XCTestCase {
    func testRecentTitlesAndManualEntry() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }

        let logGame = app.buttons["Log Game"]
        let title = app.textFields["Game name"]
        let recentGames = app.staticTexts["Recent games"]
        let keyboard = app.keyboards.firstMatch
        let titles = ["Atlas of Glass", "Riverglass Relay", "Glasswind Orchard"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 10))
        app.buttons["tab-players"].tap()

        for (index, name) in titles.enumerated() {
            logGame.tap()
            XCTAssertFalse(recentGames.exists)
            title.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            XCTAssertEqual(recentGames.exists, index > 0)
            title.typeText(name)
            XCTAssertFalse(recentGames.exists)
            XCTAssertTrue(keyboard.buttons["Done"].exists)
            title.typeText("\n")
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Done should dismiss the keyboard")
            XCTAssertEqual(title.value as? String, name)
            app.buttons["Save session"].tap()
            XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))
        }

        logGame.tap()
        title.tap()
        XCTAssertTrue(recentGames.waitForExistence(timeout: 5))
        title.typeText("gLaSs")
        for name in titles {
            XCTAssertTrue(app.buttons[name].exists)
        }
        let editor = app.scrollViews.containing(.textField, identifier: "Game name").firstMatch
        let capture = XCTAttachment(screenshot: editor.screenshot())
        capture.name = "GH25-Recent-Games"
        capture.lifetime = .keepAlways
        add(capture)

        app.buttons["Riverglass Relay"].tap()
        XCTAssertEqual(title.value as? String, "Riverglass Relay")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)
        discardChanges(in: app)

        let history = app.buttons["tab-history"]
        XCTAssertTrue(history.wait(for: \.isHittable, toEqual: true, timeout: 8))
        history.tap()
        XCTAssertTrue(history.wait(for: \.isSelected, toEqual: true, timeout: 8))
        let savedCard = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "history-session-", titles[0]
        )).firstMatch
        for _ in 0..<3 where !savedCard.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(savedCard.isHittable)
        savedCard.tap()
        let sessionActions = app.buttons["session-actions"]
        XCTAssertTrue(sessionActions.wait(for: \.isHittable, toEqual: true, timeout: 12))
        sessionActions.tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Atlas of Glass")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Atlas of Glass"].waitForExistence(timeout: 5))
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Atlas of Glass".count) + "gLaSs")
        app.buttons["Glasswind Orchard"].tap()
        XCTAssertEqual(title.value as? String, "Glasswind Orchard")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)
        discardChanges(in: app)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["3 logged"].waitForExistence(timeout: 10))
        for name in titles {
            XCTAssertTrue(app.staticTexts[name].exists)
        }
    }

    func testLogGamePreservesTabNavigationAndScrollPosition() throws {
        continueAfterFailure = false
        let me = Player(name: "Avery Lake", isMe: true)
        let friend = Player(name: "Morgan Alder")
        let sessions = (1...10).map { index in
            GameSession(game: "Starway Match \(index)", date: Date(timeIntervalSince1970: 1_750_000_000 + Double(index)),
                        entries: [Entry(playerID: me.id), Entry(playerID: friend.id)])
        }
        let journal = JournalData(players: [me, friend], sessions: sessions)
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        app.launch()
        defer { app.terminate() }

        let logGame = app.buttons["Log Game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 12))
        assertLogGameLayout(in: app)
        let oldest = try XCTUnwrap(sessions.first)
        let oldestCard = app.descendants(matching: .any)
            .matching(identifier: "history-session-\(oldest.id.uuidString)").firstMatch
        for _ in 0..<6 where !oldestCard.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(oldestCard.isHittable)
        let cardY = oldestCard.frame.minY
        discardDraft(in: app, editor: openDraft(in: app), selectedTab: "tab-history")
        XCTAssertEqual(oldestCard.frame.minY, cardY, accuracy: 2)

        app.buttons["tab-players"].tap()
        let players = app.navigationBars["Players"]
        XCTAssertTrue(players.waitForExistence(timeout: 8))
        discardDraft(in: app, editor: openDraft(in: app), selectedTab: "tab-players")
        XCTAssertTrue(players.exists)

        app.staticTexts[friend.name].tap()
        let playerDetail = app.navigationBars[friend.name]
        XCTAssertTrue(playerDetail.waitForExistence(timeout: 8))
        let editor = openDraft(in: app)
        let title = app.textFields["Game name"]
        title.tap()
        title.typeText("Discarded Solstice\n")
        editor.buttons["Cancel"].tap()
        let confirmation = app.alerts["Discard unsaved changes?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        confirmation.buttons["Keep editing"].tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Discarded Solstice")
        discardDraft(in: app, editor: editor, selectedTab: "tab-players")
        XCTAssertTrue(playerDetail.exists)

        let reopened = openDraft(in: app)
        let reopenedTitle = title.value as? String ?? ""
        XCTAssertTrue(reopenedTitle.isEmpty || reopenedTitle == title.placeholderValue)
        XCTAssertTrue(app.buttons["Remove \(me.name)"].exists)
        discardDraft(in: app, editor: reopened, selectedTab: "tab-players")

        app.buttons["tab-profile"].tap()
        let profile = app.navigationBars[me.name]
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        discardDraft(in: app, editor: openDraft(in: app), selectedTab: "tab-profile")
        XCTAssertTrue(profile.exists)
    }

    func testLogGameFitsAtAccessibilityTextSize() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }

        let logGame = app.buttons["Log Game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 12))
        XCTAssertGreaterThan(logGame.frame.height, 44)
        assertLogGameLayout(in: app)

        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "GH63-Accessibility-Text-Size"
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func assertLogGameLayout(in app: XCUIApplication) {
        let logGame = app.buttons["Log Game"]
        let tabs = ["tab-history", "tab-players", "tab-profile"].map { app.buttons[$0] }
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Log Game")).count, 1)
        XCTAssertEqual(logGame.label, "Log Game")
        XCTAssertFalse(logGame.isSelected)
        XCTAssertEqual(logGame.frame.midX, app.frame.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(logGame.frame.width, 44)
        XCTAssertGreaterThanOrEqual(logGame.frame.height, 44)
        for tab in tabs {
            XCTAssertTrue(tab.isHittable)
            XCTAssertEqual(tab.frame.width, tabs[0].frame.width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(tab.frame.height, 52)
            XCTAssertLessThan(logGame.frame.maxY, tab.frame.minY)
        }
    }

    private func openDraft(in app: XCUIApplication) -> XCUIElement {
        let logGame = app.buttons["Log Game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))
        logGame.tap()
        let editor = app.navigationBars["Log a game"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        return editor
    }

    private func discardDraft(in app: XCUIApplication, editor: XCUIElement, selectedTab: String) {
        editor.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons[selectedTab].wait(for: \.isHittable, toEqual: true, timeout: 8))
        for identifier in ["tab-history", "tab-players", "tab-profile"] {
            XCTAssertEqual(app.buttons[identifier].isSelected, identifier == selectedTab, "\(identifier) selection")
        }
    }

    private func discardChanges(in app: XCUIApplication) {
        app.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
    }
}
