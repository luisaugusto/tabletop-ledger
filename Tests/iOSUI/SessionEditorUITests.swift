import XCTest

@MainActor
final class SessionEditorUITests: XCTestCase {
    func testPhotoGallerySaveDiscardAndPaging() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_PHOTOS"] = "1"
        app.launch()
        defer { app.terminate() }

        let game = "Synthetic Photo Session"
        let editor = app.scrollViews["session-editor-scroll"]
        let editorCount = editor.staticTexts["session-photo-count"]
        let detail = app.scrollViews["session-detail-scroll"]
        let savedCount = detail.staticTexts["session-photo-count"]
        let log = app.buttons["Log game"]
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        log.tap()
        XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "Optional", timeout: 8))
        let title = app.textFields["Game name"]
        title.tap()
        title.typeText(game + "\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))

        editor.buttons["Choose photos"].tap()
        XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "2 attached", timeout: 8))
        let first = editor.buttons["Photo 1"].identifier
        let second = editor.buttons["Photo 2"].identifier
        XCTAssertNotEqual(first, second)
        let camera = editor.buttons["Take photo"]
        camera.tap()
        XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "3 attached", timeout: 8))
        let third = editor.buttons["Photo 3"].identifier
        XCTAssertNotEqual(third, second)
        camera.tap()
        XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "4 attached", timeout: 8))
        XCTAssertEqual(editor.buttons["Photo 1"].identifier, first)
        XCTAssertEqual(editor.buttons["Photo 2"].identifier, second)
        XCTAssertEqual(editor.buttons["Photo 3"].identifier, third)
        attachScreenshot(of: app, named: "GH122-Session-Photo-Editor")

        app.tapSaveSession()
        XCTAssertTrue(app.navigationBars[game].waitForExistence(timeout: 8))
        XCTAssertTrue(savedCount.wait(for: \.label, toEqual: "4 attached", timeout: 8))
        attachScreenshot(of: app, named: "GH122-Saved-Session-Gallery")
        detail.buttons["Photo 3"].tap()
        XCTAssertTrue(app.navigationBars["3 of 4"].waitForExistence(timeout: 8))
        app.swipeLeft()
        XCTAssertTrue(app.navigationBars["4 of 4"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Next photo"].isEnabled)
        app.buttons["Previous photo"].tap()
        XCTAssertTrue(app.navigationBars["3 of 4"].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars[game].waitForExistence(timeout: 8))

        editSession(in: app)
        editor.buttons["Remove photo 2"].tap()
        XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "3 attached", timeout: 8))
        XCTAssertEqual(editor.buttons["Photo 2"].identifier, third)
        discardChanges(in: app)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(savedCount.wait(for: \.label, toEqual: "4 attached", timeout: 8))
        XCTAssertEqual(detail.buttons["Photo 2"].identifier, second)

        editSession(in: app)
        for remaining in stride(from: 3, through: 1, by: -1) {
            editor.buttons["Remove photo 2"].tap()
            XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "\(remaining) attached", timeout: 8))
        }
        app.tapSaveSession()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(savedCount.wait(for: \.label, toEqual: "1 attached", timeout: 8))
        XCTAssertFalse(detail.scrollViews["session-photo-strip"].exists)
        XCTAssertEqual(detail.buttons["Photo 1"].identifier, first)
        detail.buttons["Photo 1"].tap()
        XCTAssertTrue(app.navigationBars["1 of 1"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Previous photo"].exists)
        XCTAssertFalse(app.buttons["Next photo"].exists)
        app.buttons["Done"].tap()

        editSession(in: app)
        editor.buttons["Remove photo 1"].tap()
        XCTAssertTrue(editorCount.wait(for: \.label, toEqual: "Optional", timeout: 8))
        app.tapSaveSession()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars[game].waitForExistence(timeout: 8))
        XCTAssertTrue(savedCount.waitForNonExistence(timeout: 8))
        XCTAssertFalse(detail.staticTexts["Session photos"].exists)
    }

    func testCatalogSelectionAndLinkedRecent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_CATALOG"] = """
        {"data":[
            {"kind":"expansion","id":"extra","name":"Dune Extra"},
            {"kind":"game","id":"edition-a","name":"Dune","yearPublished":2019},
            {"kind":"game","id":"edition-b","name":"Dune","yearPublished":1979},
            {"kind":"game","id":"edition-c","name":"Dune","yearPublished":1984}
        ]}
        """
        app.launch()
        defer { app.terminate() }

        let title = app.textFields["Game name"]
        let choice = app.buttons["Dune (1979)"]
        func startEntry() {
            let log = app.buttons["Log game"]
            XCTAssertTrue(log.wait(for: \.isHittable, toEqual: true, timeout: 10))
            log.tap()
            XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
            title.tap()
        }
        func chooseEdition() {
            XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 5))
            choice.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, "Dune")
            XCTAssertFalse(choice.exists)
        }

        startEntry()
        title.typeText("Dun")
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Dune (2019)"].exists)
        XCTAssertTrue(app.buttons["Dune (1984)"].exists)
        XCTAssertFalse(app.buttons["Dune Extra"].exists)
        XCTAssertTrue(app.links["The Board Game Database"].exists)
        attachScreenshot(of: app, named: "CatalogSuggestions")
        chooseEdition()
        app.tapSaveSession()
        XCTAssertTrue(app.navigationBars["Dune"].waitForExistence(timeout: 8))

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_CATALOG")
        app.launch()
        startEntry()
        XCTAssertTrue(app.staticTexts["Recent games"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Dune (2019)"].exists)
        chooseEdition()
    }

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

    private func editSession(in app: XCUIApplication) {
        app.openSessionActionsMenu()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit session"].waitForExistence(timeout: 8))
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }
}
