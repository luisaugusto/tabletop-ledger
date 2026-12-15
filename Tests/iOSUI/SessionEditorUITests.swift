import XCTest

@MainActor
final class SessionEditorUITests: XCTestCase {
    func testRecentTitlesAndManualEntry() throws {
        continueAfterFailure = false
        let manualTitle = "Atlas of Glass"
        let riverglass = "Riverglass Relay"
        let glasswind = "Glasswind Orchard"
        let me = Player(name: "Me", isMe: true)
        let guest = Player(name: "Calla Moss")
        let previousPlay = Date(timeIntervalSince1970: 1_700_000_000)
        let journal = JournalData(players: [me, guest], sessions: [
            GameSession(game: riverglass, date: previousPlay, entries: [Entry(playerID: me.id)]),
            GameSession(game: glasswind, date: previousPlay.addingTimeInterval(60), entries: [Entry(playerID: me.id)])
        ])
        let seed = try JSONEncoder().encode(journal)

        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = String(decoding: seed, as: UTF8.self)
        app.launchEnvironment["TABLETOP_LEDGER_TEST_CONTACTS"] = #"["Callum Alder"]"#
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = "record"
        app.launch()
        defer { app.terminate() }

        let logGame = app.buttons["Log game"]
        let title = app.textFields["Game name"]
        let score = app.textFields["Score for Me"]
        let recentGames = app.staticTexts["Recent games"]
        let keyboard = app.keyboards.firstMatch

        func openSavedEditor() {
            app.openSessionActionsMenu()
            let edit = app.buttons["Edit"]
            XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
            edit.tap()
            XCTAssertTrue(app.navigationBars["Edit session"].waitForExistence(timeout: 8))
            XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertEqual(title.value as? String, manualTitle)
            XCTAssertEqual(score.value as? String, "18")
        }

        func focusNewGameTitle() {
            // History can be visible while the previous sheet is still dismissing.
            XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 10))
            logGame.tap()
            XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertFalse(recentGames.exists)
            title.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            XCTAssertTrue(recentGames.waitForExistence(timeout: 5))
        }

        focusNewGameTitle()
        title.typeText("gLaSs")
        XCTAssertTrue(app.buttons[riverglass].exists)
        XCTAssertTrue(app.buttons[glasswind].exists)
        app.buttons[riverglass].tap()
        XCTAssertEqual(title.value as? String, riverglass)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)
        discardChanges(in: app)

        focusNewGameTitle()
        title.typeText(manualTitle)
        XCTAssertFalse(recentGames.exists, "An unmatched title should hide suggestions")
        let done = keyboard.buttons["Done"]
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Done should dismiss the keyboard")
        XCTAssertEqual(title.value as? String, manualTitle)
        XCTAssertTrue(app.buttons["Single score"].isSelected)
        score.tap()
        score.typeText("18\n")
        addPlayersFromSearch(in: app)

        app.tapSaveSession()
        let detail = app.navigationBars[manualTitle]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(detail.staticTexts[manualTitle].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["18"].exists)

        openSavedEditor()
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons[manualTitle].waitForExistence(timeout: 5))
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: manualTitle.count) + "gLaSs")
        app.buttons[glasswind].tap()
        XCTAssertEqual(title.value as? String, glasswind)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)
        discardChanges(in: app)

        XCTAssertTrue(detail.staticTexts[manualTitle].waitForExistence(timeout: 8),
                      "Expected the original session detail after discarding the edit")
        XCTAssertTrue(detail.buttons["session-actions"].firstMatch.exists)
        app.returnToHistoryFromSession()

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_CONTACTS")
        // The seeded sessions and the discarded edit emit no events.
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] = [
            "session_editor_discarded/manual", "session_created/manual"
        ].joined(separator: ",")
        app.launch()
        XCTAssertTrue(app.buttons["See all 3 sessions"].waitForExistence(timeout: 10))
        for name in [manualTitle, riverglass, glasswind] {
            XCTAssertTrue(recentSession(name, in: app).exists)
        }
        recentSession(manualTitle, in: app).tap()
        XCTAssertTrue(app.staticTexts["18"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Callum Alder"].exists)
        XCTAssertTrue(app.staticTexts["Calla Moss"].exists)
        openSavedEditor()
        assertBlank(app.textFields["Score for Callum Alder"])
        discardChanges(in: app)
        XCTAssertTrue(detail.waitForExistence(timeout: 8))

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
