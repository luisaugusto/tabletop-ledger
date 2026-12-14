import XCTest

@MainActor
final class SessionEditorUITests: XCTestCase {
    func testRecentTitlesAndManualEntry() throws {
        continueAfterFailure = false
        let me = Player(name: "Me", isMe: true)
        let guest = Player(name: "Calla Moss")
        let seed = try JSONEncoder().encode(JournalData(players: [me, guest]))
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = String(decoding: seed, as: UTF8.self)
        app.launchEnvironment["TABLETOP_LEDGER_TEST_CONTACTS"] = #"["Callum Alder"]"#
        app.launch()
        defer { app.terminate() }

        let logGame = app.buttons["Log game"]
        let title = app.textFields["Game name"]
        let score = app.textFields["Score for Me"]
        let recentGames = app.staticTexts["Recent games"]
        let keyboard = app.keyboards.firstMatch
        let titles = ["Atlas of Glass", "Riverglass Relay", "Glasswind Orchard"]
        XCTAssertTrue(logGame.waitForExistence(timeout: 10))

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
            if index == 0 {
                XCTAssertTrue(app.buttons["Single score"].isSelected)
                score.tap()
                score.typeText("18\n")
                addPlayersFromSearch(in: app)
            }
            app.tapSaveSession()
            let detail = app.navigationBars[name]
            XCTAssertTrue(detail.waitForExistence(timeout: 8))
            XCTAssertTrue(detail.staticTexts[name].waitForExistence(timeout: 8))
            if index == 0 {
                XCTAssertTrue(app.staticTexts["18"].exists)
            }
            app.returnToHistoryFromSession()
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

        // Reopen the saved journal with the synthetic Contacts source empty.
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_CONTACTS")
        app.launch()
        XCTAssertTrue(app.buttons["See all 3 sessions"].waitForExistence(timeout: 10))
        for name in titles {
            XCTAssertTrue(recentSession(name, in: app).exists)
        }
        recentSession("Atlas of Glass", in: app).tap()
        XCTAssertTrue(app.staticTexts["18"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Callum Alder"].exists)
        XCTAssertTrue(app.staticTexts["Calla Moss"].exists)

        app.openSessionActionsMenu()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Atlas of Glass")
        XCTAssertEqual(score.value as? String, "18")
        assertBlank(app.textFields["Score for Callum Alder"])
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Atlas of Glass"].waitForExistence(timeout: 5))
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Atlas of Glass".count) + "gLaSs")
        app.buttons["Glasswind Orchard"].tap()
        XCTAssertEqual(title.value as? String, "Glasswind Orchard")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)
        discardChanges(in: app)

        XCTAssertTrue(app.navigationBars["Atlas of Glass"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Me"].tap()
        XCTAssertTrue(app.navigationBars["Me"].waitForExistence(timeout: 8))
        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        for _ in 0..<6 where !allSessions.isHittable { app.swipeUp() }
        XCTAssertTrue(allSessions.isHittable)
        XCTAssertEqual(allSessions.value as? String, "3 logged sessions")
    }

    private func addPlayersFromSearch(in app: XCUIApplication) {
        let search = app.textFields["player-search"]
        let keyboard = app.keyboards.firstMatch
        enter("  cAl  ", into: search, in: app)
        let journalMatch = app.buttons["Add Calla Moss"]
        let contactMatch = app.buttons["Add Callum Alder"]
        XCTAssertTrue(journalMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(contactMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(journalMatch.value as? String, "Played before")
        XCTAssertEqual(contactMatch.value as? String, "Contacts")
        attachEditor("GH85-Player-Search-Matches", in: app)

        contactMatch.tap()
        assertBlank(app.textFields["Score for Callum Alder"])
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
        assertBlank(search)

        enter("callum", into: search, in: app)
        let inGame = app.buttons["Callum Alder"]
        XCTAssertTrue(inGame.waitForExistence(timeout: 5))
        XCTAssertEqual(inGame.value as? String, "In this game")
        XCTAssertFalse(inGame.isEnabled)
        XCTAssertEqual(app.buttons.matching(identifier: "Callum Alder").count, 1)
        app.buttons["Clear player search"].tap()
        XCTAssertTrue(keyboard.exists)
        assertBlank(search)
        XCTAssertTrue(journalMatch.exists)
        search.typeText("\n")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
        XCTAssertFalse(journalMatch.exists)

        enter("moss", into: search, in: app)
        XCTAssertTrue(journalMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        journalMatch.tap()
        assertBlank(app.textFields["Score for Calla Moss"])
    }

    private func recentSession(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                  "history-session-", "\(title),"))
            .firstMatch
    }

    private func discardChanges(in app: XCUIApplication) {
        app.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
    }
}
