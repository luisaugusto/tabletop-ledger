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

    func testRecentTitlesAndManualEntry() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = "record"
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

        recentSession("Atlas of Glass", in: app).tap()
        app.openSessionActionsMenu()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit session"].waitForExistence(timeout: 8))
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(title.value as? String, "Atlas of Glass")
        XCTAssertEqual(score.value as? String, "18")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Atlas of Glass"].waitForExistence(timeout: 5))
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Atlas of Glass".count) + "gLaSs")
        app.buttons["Glasswind Orchard"].tap()
        XCTAssertEqual(title.value as? String, "Glasswind Orchard")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 15), "Selecting a title should dismiss the keyboard")
        XCTAssertFalse(recentGames.exists)
        discardChanges(in: app)

        let originalDetail = app.navigationBars[titles[0]]
        XCTAssertTrue(originalDetail.staticTexts[titles[0]].waitForExistence(timeout: 8),
                      "Expected the original session detail after discarding the edit")
        XCTAssertTrue(originalDetail.buttons["session-actions"].firstMatch.exists)

        app.terminate()
        // Only the discarded new draft contributes a discard event.
        let expectedEvents = Array(repeating: "session_created/manual", count: titles.count)
            + ["session_editor_discarded/manual"]
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] = expectedEvents.joined(separator: ",")
        app.launch()
        XCTAssertTrue(app.buttons["See all 3 sessions"].waitForExistence(timeout: 10))
        for name in titles {
            XCTAssertTrue(recentSession(name, in: app).exists)
        }
        recentSession("Atlas of Glass", in: app).tap()
        XCTAssertTrue(app.staticTexts["18"].waitForExistence(timeout: 8))

        app.tabBars.buttons["Me"].tap()
        XCTAssertTrue(app.navigationBars["Me"].waitForExistence(timeout: 8))
        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        for _ in 0..<6 where !allSessions.isHittable { app.swipeUp() }
        XCTAssertTrue(allSessions.isHittable)
        XCTAssertEqual(allSessions.value as? String, "3 logged sessions")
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
