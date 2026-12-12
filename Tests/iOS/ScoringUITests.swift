import XCTest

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
        openEditor(in: app, readyWhen: persistedScore)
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

    func testLegacySessionCanEditAndRoundTripBothScoringFormats() {
        let app = launch(seed: legacyJournal)
        openSession("Synthetic legacy game", in: app)
        XCTAssertTrue(app.staticTexts["17"].exists)
        XCTAssertTrue(app.staticTexts["No score"].exists)
        openEditor(in: app)
        XCTAssertEqual(app.textFields["Score for Nora Flint"].value as? String, "17")
        selectScoreFormat("Score breakdown", in: app)
        XCTAssertFalse(app.buttons["Nora Flint"].exists, "There is no disclosure without categories")
        openCategories("Add score categories", in: app)
        for name in [" Buildings ", "Milestones", "Penalties"] {
            enter(name, into: app.textFields["New category name"], in: app, replace: false)
            tap(app.buttons["Add"].firstMatch, in: app)
        }
        app.navigationBars["Score categories"].buttons["Done"].tap()

        let nora = app.buttons["Nora Flint"]
        let ellis = app.buttons["Ellis Reed"]
        let juno = app.buttons["Juno Vale"]
        let buildings = app.textFields["Buildings subtotal for Nora Flint"]
        let milestones = app.textFields["Milestones subtotal for Nora Flint"]
        let penalties = app.textFields["Penalties subtotal for Nora Flint"]
        XCTAssertEqual(nora.value as? String, "Expanded, total No score")
        [buildings, milestones, penalties].forEach(assertBlank)
        enter("36\n", into: buildings, in: app)
        enter("0\n", into: milestones, in: app)
        enter("-4\n", into: penalties, in: app)
        XCTAssertEqual(nora.value as? String, "Expanded, total 32")

        tap(ellis, in: app)
        XCTAssertFalse(buildings.exists)
        let ellisBuildings = app.textFields["Buildings subtotal for Ellis Reed"]
        [ellisBuildings, app.textFields["Milestones subtotal for Ellis Reed"], app.textFields["Penalties subtotal for Ellis Reed"]].forEach(assertBlank)
        enter("37\n", into: ellisBuildings, in: app)
        XCTAssertEqual(ellis.value as? String, "Expanded, total 37")
        XCTAssertEqual(app.buttons["Winner for Nora Flint"].value as? String, "Selected")
        XCTAssertEqual(app.buttons["Winner for Ellis Reed"].value as? String, "Unselected")

        tap(juno, in: app)
        let junoPenalties = app.textFields["Penalties subtotal for Juno Vale"]
        assertBlank(junoPenalties)
        enter("-\n", into: junoPenalties, in: app)
        XCTAssertEqual(juno.value as? String, "Expanded, total No score")
        XCTAssertTrue(app.staticTexts["Enter a whole number."].exists)
        tap(nora, in: app)
        selectScoreFormat("Single score", in: app, expectSelection: false)
        XCTAssertFalse(app.textFields["Score for Nora Flint"].exists)
        XCTAssertTrue(app.buttons["Score breakdown"].isSelected)
        XCTAssertTrue(junoPenalties.isHittable, "Switching opens the card containing the error")
        tap(app.buttons["Save session"], in: app)
        XCTAssertTrue(app.navigationBars["Edit session"].exists)
        XCTAssertTrue(junoPenalties.isHittable, "Saving brings the field back into view")
        enter("\n", into: junoPenalties, in: app)
        assertBlank(junoPenalties)
        XCTAssertFalse(app.staticTexts["Enter a whole number."].exists)
        selectScoreFormat("Single score", in: app)
        XCTAssertEqual(app.textFields["Score for Nora Flint"].value as? String, "17")
        selectScoreFormat("Score breakdown", in: app)
        tap(nora, in: app)
        positionScoringSection(in: app)
        reveal(penalties, in: app)
        attachEditor("GH-31 by-player editor", in: app)
        tap(app.buttons["Save session"], in: app)
        assertBreakdownSummary("32", in: app)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Winner").count, 1)

        reopen(app)
        openSession("Synthetic legacy game", in: app)
        assertBreakdownSummary("32", in: app)
        openEditor(in: app)
        XCTAssertEqual(nora.value as? String, "Expanded, total 32")
        XCTAssertTrue(app.buttons["Score breakdown"].isSelected)
        selectScoreFormat("Single score", in: app)
        let noraScore = app.textFields["Score for Nora Flint"]
        XCTAssertEqual(noraScore.value as? String, "17")
        XCTAssertEqual(app.textFields["Score for Ellis Reed"].value as? String, "7")
        enter("71\n", into: noraScore, in: app)
        tap(app.buttons["Winner for Ellis Reed"], in: app)
        tap(app.buttons["Save session"], in: app)
        XCTAssertTrue(app.staticTexts["71"].exists)
        XCTAssertTrue(app.staticTexts["7"].exists)
        XCTAssertFalse(app.staticTexts["32"].exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "Winner").count, 2)

        reopen(app)
        openSession("Synthetic legacy game", in: app)
        XCTAssertTrue(app.staticTexts["71"].exists)
        openEditor(in: app)
        XCTAssertEqual(noraScore.value as? String, "71")
        selectScoreFormat("Score breakdown", in: app)
        XCTAssertEqual(buildings.value as? String, "36")
        XCTAssertEqual(milestones.value as? String, "0")
        XCTAssertEqual(penalties.value as? String, "-4")

        openCategories("Manage categories", in: app)
        let done = app.navigationBars["Score categories"].buttons["Done"]
        let rename = app.textFields.matching(NSPredicate(format: "value == %@", "Buildings")).firstMatch
        reveal(rename, in: app)
        rename.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        rename.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Buildings".count))
        XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        let emptyName = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Category name")).firstMatch
        emptyName.typeText("Structures")
        XCTAssertTrue(done.isEnabled)

        tap(app.buttons["Remove Penalties"], in: app)
        let removeCategory = app.alerts["Remove category?"]
        XCTAssertTrue(removeCategory.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Penalties")).firstMatch.exists)
        removeCategory.buttons["Cancel"].tap()
        done.tap()
        XCTAssertEqual(app.textFields["Structures subtotal for Nora Flint"].value as? String, "36")
        XCTAssertEqual(penalties.value as? String, "-4")
        XCTAssertEqual(nora.value as? String, "Expanded, total 32")

        openCategories("Manage categories", in: app)
        tap(app.buttons["Remove Penalties"], in: app)
        removeCategory.buttons["Remove category"].tap()
        done.tap()
        XCTAssertFalse(penalties.exists)
        XCTAssertEqual(nora.value as? String, "Expanded, total 36")

        tap(app.buttons["Remove Ellis Reed"], in: app)
        let removePlayer = app.alerts["Remove player?"]
        XCTAssertTrue(removePlayer.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Ellis Reed")).firstMatch.exists)
        removePlayer.buttons["Cancel"].tap()
        XCTAssertEqual(ellis.value as? String, "Collapsed, total 37")
        XCTAssertEqual(nora.value as? String, "Expanded, total 36")
        tap(app.buttons["Remove Ellis Reed"], in: app)
        removePlayer.buttons["Remove player"].tap()
        tap(app.buttons["Save session"], in: app)
        XCTAssertTrue(app.staticTexts["36"].exists)
        XCTAssertFalse(app.staticTexts["Ellis Reed"].exists)
        XCTAssertFalse(app.staticTexts["37"].exists)

        reopen(app)
        openSession("Synthetic legacy game", in: app)
        XCTAssertTrue(app.staticTexts["36"].exists)
        XCTAssertTrue(app.staticTexts["No score"].exists)
        XCTAssertFalse(app.staticTexts["Ellis Reed"].exists)
        openEditor(in: app)
        selectScoreFormat("Single score", in: app)
        let search = app.textFields["player-search"]
        enter(" lLi ", into: search, in: app)
        let ellisMatch = app.buttons["Add Ellis Reed"]
        XCTAssertTrue(ellisMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        ellisMatch.tap()
        assertBlank(app.textFields["Score for Ellis Reed"])
        selectScoreFormat("Score breakdown", in: app)
        tap(ellis, in: app)
        assertBlank(app.textFields["Structures subtotal for Ellis Reed"])
    }

    private func launch(seed: String? = nil, contacts: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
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
        XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 8), file: file, line: line)
    }

    private func openEditor(in app: XCUIApplication, readyWhen field: XCUIElement? = nil,
                            file: StaticString = #filePath, line: UInt = #line) {
        let menu = app.buttons["session-actions"]
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 12), file: file, line: line)
        menu.tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
        edit.tap()
        // Watch the editor content directly when the caller needs a particular field.
        // The navigation bar can still be transitioning after the menu closes.
        let editor = field ?? app.navigationBars["Edit session"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12), "Expected the session editor to open", file: file, line: line)
    }

    private func openCategories(_ button: String, in app: XCUIApplication) {
        let control = app.buttons[button]
        XCTAssertTrue(control.waitForExistence(timeout: 4), app.debugDescription)
        tap(control, in: app)
        XCTAssertTrue(app.navigationBars["Score categories"].exists)
    }

    private func selectScoreFormat(_ title: String, in app: XCUIApplication, expectSelection: Bool = true,
                                   file: StaticString = #filePath, line: UInt = #line) {
        positionScoringSection(in: app)
        let segment = app.buttons[title]
        reveal(segment, in: app, file: file, line: line)
        segment.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selected = segment.isSelected
        if selected != expectSelection {
            add(XCTAttachment(screenshot: app.screenshot()))
            XCTFail("Unexpected selection for \(title). \(segment.debugDescription)", file: file, line: line)
        }
    }

    private func positionScoringSection(in app: XCUIApplication) {
        let heading = app.staticTexts["Players & scores"]
        let viewport = app.scrollViews.firstMatch
        let top = app.navigationBars.firstMatch.frame.maxY + 18
        // Keep the segmented control below the translucent navigation bar.
        for _ in 0..<3 {
            let distance = top - heading.frame.minY
            if abs(distance) < 12 { return }
            let start = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.48))
            let end = start.withOffset(CGVector(dx: 0, dy: min(max(distance, -270), 270)))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    private func assertBreakdownSummary(_ total: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[total].exists, file: file, line: line)
        XCTAssertTrue(app.staticTexts["37"].exists, file: file, line: line)
        XCTAssertTrue(app.staticTexts["No score"].exists, file: file, line: line)
        XCTAssertFalse(app.staticTexts["17"].exists, file: file, line: line)
    }

    private func assertBlank(_ field: XCUIElement) {
        XCTAssertTrue(field.exists, field.debugDescription)
        let value = field.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue, "Expected a blank \(field.label), found \(value)")
    }

    private func enter(_ text: String, into field: XCUIElement, in app: XCUIApplication, replace: Bool = true,
                       file: StaticString = #filePath, line: UInt = #line) {
        reveal(field, in: app, file: file, line: line)
        if replace, let value = field.value as? String, value != field.placeholderValue, !value.isEmpty {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        } else {
            field.tap()
        }
        field.typeText(text)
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

    private let legacyJournal = """
    {
      "players": [
        {"id":"00000000-0000-0000-0000-000000000001","name":"Nora Flint","isMe":true},
        {"id":"00000000-0000-0000-0000-000000000002","name":"Ellis Reed","isMe":false},
        {"id":"00000000-0000-0000-0000-000000000003","name":"Juno Vale","isMe":false}
      ],
      "sessions": [{
        "id":"00000000-0000-0000-0000-000000000004","game":"Synthetic legacy game","date":780000000,"rating":0,"notes":"",
        "entries": [
          {"id":"00000000-0000-0000-0000-000000000005","playerID":"00000000-0000-0000-0000-000000000001","score":"17","isWinner":true},
          {"id":"00000000-0000-0000-0000-000000000006","playerID":"00000000-0000-0000-0000-000000000002","score":"7","isWinner":false},
          {"id":"00000000-0000-0000-0000-000000000007","playerID":"00000000-0000-0000-0000-000000000003","score":"","isWinner":false}
        ]
      }]
    }
    """
}
