import XCTest

@MainActor
final class ScoringUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testNewSessionDefaultsToSingleScore() throws {
        let me = Player(name: "Me", isMe: true)
        let guest = Player(name: "Calla Moss")
        let history = GameSession(game: "Synthetic valley game", date: Date(timeIntervalSince1970: 1_700_000_000),
                                  entries: [Entry(playerID: me.id), Entry(playerID: guest.id)])
        let seed = try JSONEncoder().encode(JournalData(players: [me, guest], sessions: [history]))
        let app = launch(seed: String(decoding: seed, as: UTF8.self), contacts: #"["Callum Alder"]"#)
        let log = app.buttons["Log game"]
        XCTAssertTrue(log.waitForExistence(timeout: 15))
        log.tap()
        enter("Synthetic trail game\n", into: app.textFields["Game name"], in: app)
        enter("18\n", into: app.textFields["Score for Me"], in: app)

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
        let contactScore = app.textFields["Score for Callum Alder"]
        assertBlank(contactScore)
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
        tap(app.buttons["Save session"], in: app)

        // Reopen the same synthetic journal with Contacts unavailable.
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_CONTACTS")
        reopen(app)
        openSession("Synthetic trail game", in: app)
        XCTAssertTrue(app.staticTexts["18"].exists)
        XCTAssertTrue(app.staticTexts["Callum Alder"].exists)
        XCTAssertTrue(app.staticTexts["Calla Moss"].exists)
        let persistedScore = app.textFields["Score for Me"]
        openEditor(in: app)
        XCTAssertTrue(persistedScore.waitForExistence(timeout: 12))
        XCTAssertEqual(persistedScore.value as? String, "18")
        assertBlank(contactScore)

        selectScoreFormat("Score breakdown", in: app)
        enter("  Vesper Ix  ", into: search, in: app)
        let create = app.buttons["Create Vesper Ix"]
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 5))
        attachEditor("GH85-Player-Search-Create", in: app)
        create.tap()
        XCTAssertTrue(app.buttons["Remove Vesper Ix"].exists)
        tap(app.buttons["Save session"], in: app)
        XCTAssertTrue(app.staticTexts["Vesper Ix"].exists)
    }

    func testEditingAndReopeningScoringFormats() throws {
        let nora = Player(name: "Nora Flint", isMe: true)
        let ellis = Player(name: "Ellis Reed")
        let juno = Player(name: "Juno Vale")
        let penalties = ScoreCategory(name: "Fees")
        // Keep the inactive breakdown from a previous edit. Only Base is new.
        let session = GameSession(
            game: "Synthetic scoring game",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            entries: [
                Entry(playerID: nora.id, score: "17", isWinner: true, subtotals: [penalties.id: "-4"]),
                Entry(playerID: ellis.id, score: "7", subtotals: [penalties.id: "37"]),
                Entry(playerID: juno.id)
            ],
            scoreFormat: .single,
            scoreCategories: [penalties]
        )
        let seed = try JSONEncoder().encode(JournalData(players: [nora, ellis, juno], sessions: [session]))
        let app = launch(seed: String(decoding: seed, as: UTF8.self))
        defer { app.terminate() }

        openSession(session, in: app)
        XCTAssertTrue(app.staticTexts["17"].exists)
        XCTAssertTrue(app.staticTexts["No score"].exists)
        openEditor(in: app)
        let singleScore = app.textFields["Score for Nora Flint"]
        XCTAssertEqual(singleScore.value as? String, "17")
        selectScoreFormat("Score breakdown", in: app)
        editCategories(in: app)

        let base = app.textFields["Base subtotal for Nora Flint"]
        let penalty = app.textFields["Penalties subtotal for Nora Flint"]
        XCTAssertEqual(penalty.value as? String, "-4")
        assertBlank(base)
        enter("36\n", into: base, in: app)
        XCTAssertEqual(app.buttons["Nora Flint"].value as? String, "Expanded, total 32")
        XCTAssertEqual(app.buttons["Ellis Reed"].value as? String, "Collapsed, total 37")
        XCTAssertEqual(app.buttons["Winner for Nora Flint"].value as? String, "Selected")
        XCTAssertEqual(app.buttons["Winner for Ellis Reed"].value as? String, "Unselected")
        verifyInvalidSubtotal(in: app, otherField: base)

        app.tapSaveSession()
        assertBreakdownSummary(in: app)
        reopen(app)
        openSession(session, in: app)
        assertBreakdownSummary(in: app)
        openEditor(in: app)
        XCTAssertTrue(app.buttons["Score breakdown"].isSelected)
        XCTAssertEqual(app.buttons["Nora Flint"].value as? String, "Expanded, total 32")
        XCTAssertEqual(base.value as? String, "36")
        XCTAssertEqual(penalty.value as? String, "-4")

        selectScoreFormat("Single score", in: app)
        XCTAssertEqual(singleScore.value as? String, "17")
        XCTAssertEqual(app.textFields["Score for Ellis Reed"].value as? String, "7")
        enter("71\n", into: singleScore, in: app, replacing: "17")
        tap(app.buttons["Winner for Ellis Reed"], in: app)
        app.tapSaveSession()
        XCTAssertTrue(app.staticTexts["71"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["7"].exists)
        XCTAssertFalse(app.staticTexts["32"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Winner").count, 2)

        openEditor(in: app)
        XCTAssertEqual(singleScore.value as? String, "71")
        selectScoreFormat("Score breakdown", in: app)
        XCTAssertEqual(base.value as? String, "36")
        verifyCategoryAndPlayerRemoval(in: app)
    }

    private func editCategories(in app: XCUIApplication) {
        let categories = openCategories(in: app)
        enter(" Base ", into: app.textFields["New category name"], in: app)
        tap(app.buttons["Add"].firstMatch, in: app)

        let done = categories.buttons["Done"]
        let rename = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Category name")).firstMatch
        XCTAssertEqual(rename.value as? String, "Fees")
        enter("", into: rename, in: app, replacing: "Fees")
        XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        rename.typeText("Penalties")
        XCTAssertTrue(done.isEnabled)

        tap(app.buttons["Remove Penalties"], in: app)
        let removeCategory = app.alerts["Remove category?"]
        XCTAssertTrue(removeCategory.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Penalties")).firstMatch.exists)
        removeCategory.buttons["Cancel"].tap()
        done.tap()
    }

    private func verifyInvalidSubtotal(in app: XCUIApplication, otherField: XCUIElement) {
        let juno = app.buttons["Juno Vale"]
        let junoPenalties = app.textFields["Penalties subtotal for Juno Vale"]
        tap(juno, in: app)
        XCTAssertFalse(otherField.exists)
        assertBlank(junoPenalties)
        enter("-\n", into: junoPenalties, in: app)
        XCTAssertEqual(juno.value as? String, "Expanded, total No score")
        XCTAssertTrue(app.staticTexts["Enter a whole number."].exists)

        tap(app.buttons["Nora Flint"], in: app)
        selectScoreFormat("Single score", in: app, expectSelection: false)
        XCTAssertFalse(app.textFields["Score for Nora Flint"].exists)
        XCTAssertTrue(app.buttons["Score breakdown"].isSelected)
        XCTAssertTrue(junoPenalties.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "Switching opens the card containing the error")
        app.tapSaveSession()
        XCTAssertTrue(app.navigationBars["Edit session"].exists)
        XCTAssertTrue(junoPenalties.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "Saving brings the field back into view")
        enter("\n", into: junoPenalties, in: app, replacing: "-")
        assertBlank(junoPenalties)
        XCTAssertFalse(app.staticTexts["Enter a whole number."].exists)
    }

    private func verifyCategoryAndPlayerRemoval(in app: XCUIApplication) {
        let nora = app.buttons["Nora Flint"]
        let ellis = app.buttons["Ellis Reed"]

        tap(app.buttons["Remove Ellis Reed"], in: app)
        let removePlayer = app.alerts["Remove player?"]
        XCTAssertTrue(removePlayer.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Ellis Reed")).firstMatch.exists)
        removePlayer.buttons["Cancel"].tap()
        XCTAssertEqual(ellis.value as? String, "Collapsed, total 37")
        XCTAssertEqual(nora.value as? String, "Expanded, total 32")
        app.buttons["Remove Ellis Reed"].tap()
        removePlayer.buttons["Remove player"].tap()
        XCTAssertFalse(ellis.exists)

        let search = app.textFields["player-search"]
        enter(" lLi ", into: search, in: app)
        let ellisMatch = app.buttons["Add Ellis Reed"]
        XCTAssertTrue(ellisMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        ellisMatch.tap()
        tap(ellis, in: app)
        assertBlank(app.textFields["Penalties subtotal for Ellis Reed"])
        assertBlank(app.textFields["Base subtotal for Ellis Reed"])

        let categories = openCategories(in: app)
        let removeCategory = app.alerts["Remove category?"]
        let removePenalties = app.buttons["Remove Penalties"]
        tap(removePenalties, in: app)
        removeCategory.buttons["Remove category"].tap()
        XCTAssertTrue(removePenalties.waitForNonExistence(timeout: 5))

        tap(app.buttons["Remove Base"], in: app)
        removeCategory.buttons["Remove category"].tap()
        categories.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Add score categories"].exists)
        XCTAssertFalse(nora.exists, "There is no disclosure without categories")
        selectScoreFormat("Single score", in: app)
        assertBlank(app.textFields["Score for Ellis Reed"])
    }

    private func launch(seed: String, contacts: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = "temporary"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = seed
        app.launchEnvironment["TABLETOP_LEDGER_TEST_CONTACTS"] = contacts
        app.launch()
        return app
    }

    private func attachEditor(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reopen(_ app: XCUIApplication) {
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_JOURNAL_JSON")
        app.launch()
    }

    private func openSession(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let session = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                  "history-session-", "\(name),"))
            .firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 15), file: file, line: line)
        tap(session, in: app, file: file, line: line)
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func openSession(_ session: GameSession, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let row = app.descendants(matching: .any).matching(identifier: "history-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), file: file, line: line)
        tap(row, in: app, file: file, line: line)
        XCTAssertTrue(app.navigationBars[session.game].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func openEditor(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.openSessionActionsMenu(file: file, line: line)
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
        edit.tap()
        XCTAssertTrue(app.scrollViews["session-editor-scroll"].waitForExistence(timeout: 8), file: file, line: line)
    }

    @discardableResult
    private func openCategories(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let editor = app.scrollViews["session-editor-scroll"]
        let manage = editor.buttons["Manage categories"]
        let bar = editorNavigationBar(in: app)
        XCTAssertTrue(manage.waitForExistence(timeout: 8), file: file, line: line)
        // XCTest can mark the edge of a row hittable even when its center is
        // under the translucent navigation bar. Scroll it clear before tapping.
        let safeTop = max(editor.frame.minY, bar.frame.maxY) + 18
        let safeBottom = editor.frame.maxY - 18
        let target = (safeTop + safeBottom) / 2
        for _ in 0..<6 {
            let frame = manage.frame
            if manage.isHittable && frame.minY >= safeTop && frame.maxY <= safeBottom { break }
            let start = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
            let delta = min(max(target - frame.midY, -250), 250)
            let end = start.withOffset(CGVector(dx: 0, dy: delta))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTAssertTrue(manage.isHittable && manage.frame.minY >= safeTop && manage.frame.maxY <= safeBottom,
                      "Manage categories must be completely visible in the editor", file: file, line: line)
        manage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let categories = app.navigationBars["Score categories"]
        XCTAssertTrue(categories.waitForExistence(timeout: 5), file: file, line: line)
        return categories
    }

    private func editorNavigationBar(in app: XCUIApplication) -> XCUIElement {
        app.navigationBars.matching(NSPredicate(
            format: "identifier IN %@", ["Edit session", "Log a game"]
        )).firstMatch
    }

    private func selectScoreFormat(_ title: String, in app: XCUIApplication, expectSelection: Bool = true,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let viewport = app.scrollViews["session-editor-scroll"]
        // The full-screen editor can leave the saved detail in XCTest's
        // accessibility snapshot. Both screens have a Players & scores heading.
        let segment = viewport.buttons[title]
        let heading = viewport.staticTexts["Players & scores"]
        let editorBar = editorNavigationBar(in: app)
        XCTAssertTrue(editorBar.waitForExistence(timeout: 8), file: file, line: line)
        let top = editorBar.frame.maxY + 18
        // Keep the segmented control below the translucent navigation bar.
        for _ in 0..<3 {
            let distance = top - heading.frame.minY
            if abs(distance) < 12 { break }
            let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.48))
            let end = start.withOffset(CGVector(dx: 0, dy: min(max(distance, -270), 270)))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        reveal(segment, in: app, file: file, line: line)
        segment.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(segment.isSelected, expectSelection, file: file, line: line)
    }

    private func assertBreakdownSummary(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts["32"].waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertTrue(app.staticTexts["37"].exists, file: file, line: line)
        XCTAssertTrue(app.staticTexts["No score"].exists, file: file, line: line)
        XCTAssertFalse(app.staticTexts["17"].exists, file: file, line: line)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Winner").count, 1, file: file, line: line)
    }

    private func assertBlank(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(field.exists, field.debugDescription, file: file, line: line)
        let value = field.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue, "Expected a blank \(field.label), found \(value)", file: file, line: line)
    }

    private func enter(_ text: String, into field: XCUIElement, in app: XCUIApplication, replacing previous: String = "",
                       file: StaticString = #filePath, line: UInt = #line) {
        reveal(field, in: app, file: file, line: line)
        if previous.isEmpty {
            field.tap()
        } else {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), file: file, line: line)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + text)
    }

    private func tap(_ control: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        reveal(control, in: app, file: file, line: line)
        control.tap()
    }

    private func reveal(_ control: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.exists, control.debugDescription, file: file, line: line)
        guard !control.isHittable else { return }
        let scroll = app.scrollViews.firstMatch
        let viewport = scroll.isHittable ? scroll : app
        for _ in 0..<8 where !control.isHittable {
            let scrollDown = control.frame.midY > viewport.frame.midY
            let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: scrollDown ? 0.72 : 0.30))
            let end = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: scrollDown ? 0.30 : 0.72))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(control.isHittable, control.debugDescription, file: file, line: line)
    }
}
