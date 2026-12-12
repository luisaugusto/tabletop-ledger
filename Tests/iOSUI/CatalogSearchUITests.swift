import XCTest

@MainActor
final class CatalogSearchUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testInlineResultsAndCatalogIDRoundTrip() throws {
        let app = try launch()
        defer { app.terminate() }
        let title = startDraft(in: app)
        XCTAssertTrue(app.buttons["Kiteworks Basin"].exists)
        XCTAssertFalse(app.staticTexts["BoardGameGeek"].exists)

        title.typeText("Kiteworks")
        let recent = app.buttons["Kiteworks Basin"]
        let newer = app.buttons["boardgamegeek-result-9100001"]
        let older = app.buttons["boardgamegeek-result-9100002"]
        let undated = app.buttons["boardgamegeek-result-9100003"]
        XCTAssertTrue(newer.waitForExistence(timeout: 8))
        XCTAssertTrue(recent.exists)
        XCTAssertTrue(app.buttons["Kiteworks Drift"].exists)
        XCTAssertEqual(newer.label, "Kiteworks Harbor, 2026")
        XCTAssertEqual(older.label, "Kiteworks Harbor, 2011")
        XCTAssertEqual(undated.label, "Kiteworks and the Storm Over Tern Island")
        XCTAssertLessThan(recent.frame.minY, newer.frame.minY)
        XCTAssertLessThan(undated.frame.minY, app.buttons["use-manual-title"].frame.minY)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "GH26-Inline-Catalog"
        capture.lifetime = .keepAlways
        add(capture)

        older.tap()
        XCTAssertEqual(title.value as? String, "Kiteworks Harbor")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        save(in: app, count: 3)
        reopen(app, expecting: "[9100002]")

        let editTitle = editHarbor(in: app)
        XCTAssertEqual(editTitle.value as? String, "Kiteworks Harbor")
        editTitle.tap()
        app.keyboards.firstMatch.buttons["Done"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        save(in: app, count: 3, returnToHistory: false)
        reopen(app, expecting: "[9100002]")

        editHarbor(in: app).tap()
        XCTAssertTrue(newer.waitForExistence(timeout: 8))
        newer.tap()
        save(in: app, count: 3, returnToHistory: false)
        reopen(app, expecting: "[9100001]")

        let retitle = editHarbor(in: app)
        retitle.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        retitle.typeText(" Revised\n")
        XCTAssertEqual(retitle.value as? String, "Kiteworks Harbor Revised")
        save(in: app, count: 3, returnToHistory: false)
        reopen(app, expecting: "[]")
        XCTAssertTrue(app.recentSession(titled: "Kiteworks Harbor Revised").waitForExistence(timeout: 8))
    }

    func testLatestQueryWinsAfterQueryChangeAndFocusLoss() throws {
        let app = try launch()
        defer { app.terminate() }
        let title = startDraft(in: app)
        let searching = app.descendants(matching: .any)["boardgamegeek-searching"]
        let current = app.buttons["boardgamegeek-result-9100005"]
        let stale = app.buttons["boardgamegeek-result-9100004"]

        title.typeText("Slow")
        XCTAssertTrue(searching.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        title.typeText("x")
        XCTAssertTrue(app.staticTexts["No BoardGameGeek matches"].waitForExistence(timeout: 5))
        title.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertFalse(stale.waitForExistence(timeout: 7))
        XCTAssertTrue(current.exists)

        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "Focus")
        XCTAssertTrue(searching.waitForExistence(timeout: 5))
        XCTAssertFalse(current.exists)
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        title.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertFalse(searching.exists)
        title.tap()
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertFalse(stale.waitForExistence(timeout: 7))
        XCTAssertTrue(current.exists)
    }

    func testManualSaveWithoutCatalogResults() throws {
        let app = try launch()
        defer { app.terminate() }

        startDraft(in: app).typeText("Pending")
        XCTAssertTrue(app.descendants(matching: .any)["boardgamegeek-searching"].waitForExistence(timeout: 5))
        save(in: app, count: 3, withKeyboard: true)

        startDraft(in: app).typeText("Empty")
        XCTAssertTrue(app.staticTexts["No BoardGameGeek matches"].waitForExistence(timeout: 5))
        app.buttons["use-manual-title"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        save(in: app, count: 4)

        startDraft(in: app).typeText("Offline")
        XCTAssertTrue(app.staticTexts["BoardGameGeek is unavailable"].waitForExistence(timeout: 5))
        app.buttons["use-manual-title"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        save(in: app, count: 5)
        reopen(app, expecting: "[]")
    }

    private func launch() throws -> XCUIApplication {
        let me = Player(name: "Ione Brook", isMe: true)
        let sessions = ["Kiteworks Basin", "Kiteworks Drift"].enumerated().map { index, title in
            GameSession(game: title, date: Date(timeIntervalSince1970: 1_710_000_000 - Double(index) * 86_400),
                        entries: [Entry(playerID: me.id)])
        }
        let fixture = JournalData(players: [me], sessions: sessions)
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(fixture).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString,
            "TABLETOP_LEDGER_TEST_CATALOG": "1",
        ]
        app.launch()
        return app
    }

    private func startDraft(in app: XCUIApplication) -> XCUIElement {
        let logGame = app.buttons["Log game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 12))
        logGame.tap()
        let title = app.textFields["Game name"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        return title
    }

    private func editHarbor(in app: XCUIApplication) -> XCUIElement {
        let harbor = app.recentSession(titled: "Kiteworks Harbor")
        XCTAssertTrue(harbor.wait(for: \.isHittable, toEqual: true, timeout: 8))
        harbor.tap()
        let actions = app.buttons["session-actions"]
        XCTAssertTrue(actions.wait(for: \.isHittable, toEqual: true, timeout: 8))
        actions.tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        let title = app.textFields["Game name"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        return title
    }

    private func save(in app: XCUIApplication, count: Int, returnToHistory: Bool = true, withKeyboard: Bool = false) {
        let save = app.buttons["Save session"]
        let editor = app.scrollViews.containing(.textField, identifier: "Game name").firstMatch
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<5 where !save.isHittable {
            let frame = editor.frame
            // The editor's accessibility frame can extend behind the keyboard.
            let visibleBottom = keyboard.exists ? min(frame.maxY, keyboard.frame.minY) : frame.maxY
            let visibleHeight = visibleBottom - frame.minY
            guard visibleHeight > 0 else {
                XCTFail("Expected a visible area of the session editor to scroll")
                return
            }
            let top = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            let start = top.withOffset(CGVector(dx: 0, dy: visibleHeight * 0.85))
            let end = top.withOffset(CGVector(dx: 0, dy: visibleHeight * 0.15))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertTrue(save.isHittable, "Expected to reach Save session for the \(count)-session journal")
        if withKeyboard { XCTAssertTrue(keyboard.exists) }
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 8))
        if returnToHistory {
            app.returnToHistoryFromSession()
            XCTAssertTrue(app.buttons["See all \(count) sessions"].waitForExistence(timeout: 8))
        }
    }

    private func reopen(_ app: XCUIApplication, expecting ids: String) {
        app.terminate()
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_CATALOG_IDS"] = ids
        app.launch()
        XCTAssertTrue(app.buttons["Log game"].waitForExistence(timeout: 12), "Expected the saved synthetic journal to reopen")
    }
}
