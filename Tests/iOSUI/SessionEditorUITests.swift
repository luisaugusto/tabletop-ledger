import XCTest

@MainActor
final class SessionEditorUITests: XCTestCase {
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
}
