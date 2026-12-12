import XCTest

@MainActor
final class SessionEditorUITests: XCTestCase {
    func testRecentTitlesAndManualEntry() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }

        let logGame = app.buttons["Log game"]
        let title = app.textFields["Game name"]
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
            app.tapSaveSession()
            XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 8))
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

        app.recentSession(titled: "Atlas of Glass").tap()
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
        XCTAssertTrue(app.buttons["See all 3 sessions"].waitForExistence(timeout: 10))
        for name in titles {
            XCTAssertTrue(app.recentSession(titled: name).exists)
        }

        app.tabBars.buttons["Me"].tap()
        XCTAssertTrue(app.navigationBars["Me"].waitForExistence(timeout: 8))
        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        for _ in 0..<6 where !allSessions.isHittable { app.swipeUp() }
        XCTAssertTrue(allSessions.isHittable)
        XCTAssertEqual(allSessions.value as? String, "3 logged sessions")
    }

    private func discardChanges(in app: XCUIApplication) {
        app.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
    }
}

@MainActor
extension XCUIApplication {
    func recentSession(titled title: String) -> XCUIElement {
        descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                  "history-session-", "\(title),"))
            .firstMatch
    }
}
