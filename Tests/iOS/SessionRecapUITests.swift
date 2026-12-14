import XCTest
import UIKit

@MainActor
final class SessionRecapUITests: XCTestCase {
    private let players = [
        Player(name: "Arden Pike", isMe: true),
        Player(name: "Wren Bramble-Northwind Hollowell"),
        Player(name: "Sorrel Lane"),
        Player(name: "Mika Flint")
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testEditingFromRecentAndAllSessionsReturnsToHistoryRoot() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["", "65"])
        let app = try launch(journalWith: session)
        openSavedSession(session, in: app)

        openEditor(in: app)
        let score = app.textFields["Score for \(players[0].name)"]
        XCTAssertTrue(score.wait(for: \.isHittable, toEqual: true, timeout: 8))
        score.tap()
        score.typeText("81")
        app.tapSaveSession()

        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts["81"].waitForExistence(timeout: 8))
        assertBackReturnsToHistory(sessionCount: 1, in: app)

        let seeAll = app.buttons["See all 1 session"]
        XCTAssertTrue(seeAll.wait(for: \.isHittable, toEqual: true, timeout: 8))
        seeAll.tap()
        openSessionFromAllSessions(session, in: app)
        editWinnerAndAssertReturnToHistory(session, isWinner: true, in: app)
    }

    func testEditingFromPlayerHistoryAndProfileReturnsToHistoryRoot() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["81", "65"])
        let app = try launch(journalWith: session)
        let playersTab = app.tabBars.buttons["Players"]
        XCTAssertTrue(playersTab.wait(for: \.isHittable, toEqual: true, timeout: 15))
        playersTab.tap()
        let player = app.staticTexts[players[1].name]
        XCTAssertTrue(player.wait(for: \.isHittable, toEqual: true, timeout: 8))
        player.tap()
        let saved = app.buttons["player-session-\(session.id.uuidString)"]
        XCTAssertTrue(saved.wait(for: \.isHittable, toEqual: true, timeout: 8))
        saved.tap()

        editWinnerAndAssertReturnToHistory(session, isWinner: true, in: app)

        let meTab = app.tabBars.buttons["Me"]
        XCTAssertTrue(meTab.wait(for: \.isHittable, toEqual: true, timeout: 8))
        meTab.tap()
        XCTAssertTrue(app.navigationBars[players[0].name].waitForExistence(timeout: 8))

        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        for _ in 0..<6 where !allSessions.isHittable { app.swipeUp() }
        XCTAssertTrue(allSessions.isHittable)
        allSessions.tap()
        openSessionFromAllSessions(session, in: app)
        editWinnerAndAssertReturnToHistory(session, isWinner: false, in: app)
    }

    func testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["72", "65"])
        let app = try launch(journalWith: session, analytics: "record")
        openSavedSession(session, in: app)

        tapSessionAction("Edit", in: app)
        let edit = app.navigationBars["Edit session"]
        let title = app.textFields["Game name"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
        title.tap()
        title.typeText(" revised\n")
        edit.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
        assertSessionDetail(session.game, in: app)

        tapSessionAction("Play Again", in: app)
        let editor = app.navigationBars["Log a game"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()

        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts["72"].exists)

        tapSessionAction("Play Again", in: app)
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        let keepEditing = app.alerts["Discard unsaved changes?"].buttons["Keep editing"]
        XCTAssertTrue(keepEditing.wait(for: \.isHittable, toEqual: true, timeout: 8))
        keepEditing.tap()
        XCTAssertTrue(editor.buttons["Cancel"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        app.tapSaveSession()

        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts["No score"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["72"].exists)
        openPreview(in: app)
        XCTAssertFalse(app.switches["include-session-photo"].exists)
        app.buttons["close-recap-preview"].tap()
        assertBackReturnsToHistory(sessionCount: 2, in: app)

        let logGame = app.buttons["Log game"]
        logGame.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))

        logGame.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let manualGameTitle = "Synthetic game"
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
        title.tap()
        title.typeText(manualGameTitle + "\n")
        app.tapSaveSession()
        assertSessionDetail(manualGameTitle, in: app)
        assertBackReturnsToHistory(sessionCount: 3, in: app)

        logGame.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(editor.waitForExistence(timeout: 8), "Expected the draft to stay open after backgrounding")
        app.terminate()
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] = [
            "play_again_used", "session_editor_discarded/play_again",
            "play_again_used", "session_created/play_again",
            "session_editor_discarded/manual", "session_created/manual"
        ].joined(separator: ",")
        app.launch()
        XCTAssertTrue(app.buttons["Log game"].wait(for: \.isHittable, toEqual: true, timeout: 15),
                      "Expected the app to verify the recorded PostHog events on launch")
    }

    func testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["72", "72", "65", " \t "],
                                  winners: [0, 1], photo: boardPhoto())
        let app = try launch(journalWith: session, analytics: "consent")
        let decline = app.buttons["Not now"]
        XCTAssertTrue(decline.waitForExistence(timeout: 10))
        for _ in 0..<6 where !decline.isHittable { app.swipeUp() }
        XCTAssertTrue(decline.isHittable)
        decline.tap()
        XCTAssertTrue(decline.waitForNonExistence(timeout: 8))
        openSavedSession(session, in: app)

        let invite = app.descendants(matching: .any).matching(identifier: "invite-to-session").firstMatch
        for _ in 0..<3 where !invite.isHittable { app.swipeUp() }
        XCTAssertTrue(invite.wait(for: \.isHittable, toEqual: true, timeout: 8))
        invite.tap()
        let invitationPreview = app.navigationBars["Invite to session"]
        XCTAssertTrue(invitationPreview.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["What they’ll see"].exists)
        XCTAssertEqual(app.staticTexts["shared-game"].label, session.game)
        let firstScore = app.descendants(matching: .any).matching(identifier: "shared-score-row-0").firstMatch
        XCTAssertTrue(firstScore.label.contains(players[0].name))
        XCTAssertTrue(firstScore.label.contains("72"))
        XCTAssertTrue(firstScore.label.contains("Co-winner"))
        XCTAssertFalse(app.staticTexts[session.notes].exists)
        XCTAssertTrue(app.buttons["choose-how-to-invite"].isHittable)
        invitationPreview.buttons.firstMatch.tap()
        assertSessionDetail(session.game, in: app)

        openPreview(in: app)
        let image = app.images["recap-preview-image"]
        let includePhoto = app.switches["include-session-photo"]
        let share = app.buttons["share-recap-image"]
        let summary = "Mosslight Routes. Arden Pike. 72. Co-winner. Wren Bramble-Northwind Hollowell. 72. Co-winner. Sorrel Lane. 65. Mika Flint. No score."
        XCTAssertEqual(includePhoto.value as? String, "0")
        XCTAssertEqual(image.label, "\(summary) Session photo excluded")
        attachPreview(app, named: "forest-photo-off")

        // SwiftUI may expose the native switch inside the accessibility row.
        let photoSwitch = includePhoto.switches.firstMatch
        let toggleControl = photoSwitch.exists ? photoSwitch : includePhoto
        XCTAssertTrue(toggleControl.wait(for: \.isHittable, toEqual: true, timeout: 8))
        toggleControl.tap()
        let photoEnabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "1"), object: includePhoto
        )
        XCTAssertEqual(XCTWaiter.wait(for: [photoEnabled], timeout: 8), .completed,
                       "The recap should include the photo only after explicit opt-in.")
        XCTAssertTrue(image.label.hasSuffix(". Session photo included"))
        attachPreview(app, named: "forest-photo-on")

        share.tap()
        let shareSheet = app.otherElements["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 12), "Expected the native iOS share sheet")
        dismissShareSheet(shareSheet, in: app)
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8), "Expected the preview after cancelling the share sheet")
        XCTAssertEqual(includePhoto.value as? String, "1")
        XCTAssertTrue(image.label.hasSuffix(". Session photo included"))

        app.buttons["close-recap-preview"].tap()
        XCTAssertTrue(app.navigationBars[session.game].waitForExistence(timeout: 8))
        tapSessionAction("Share recap", in: app)
        XCTAssertTrue(includePhoto.waitForExistence(timeout: 8))
        XCTAssertEqual(includePhoto.value as? String, "0")
        XCTAssertTrue(image.label.hasSuffix(". Session photo excluded"))
        app.buttons["close-recap-preview"].tap()
        assertSessionDetail(session.game, in: app)
        XCTAssertTrue(app.staticTexts[session.notes].exists)

        assertBackReturnsToHistory(sessionCount: 1, in: app)
        let sharedLink = app.descendants(matching: .any).matching(identifier: "open-shared-with-me").firstMatch
        for _ in 0..<3 where !sharedLink.isHittable { app.swipeUp() }
        XCTAssertTrue(sharedLink.wait(for: \.isHittable, toEqual: true, timeout: 8))
        sharedLink.tap()
        XCTAssertTrue(app.navigationBars["Shared with Me"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No shared sessions"].exists)

        // Relaunch using the same fixture and require the saved bytes to match.
        app.terminate()
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_JOURNAL"] = "1"
        app.launch()
        XCTAssertTrue(historyRow(for: session, in: app).wait(for: \.isHittable, toEqual: true, timeout: 15),
                      "Expected the seed session after the app verified the saved journal bytes")
        XCTAssertFalse(app.buttons["Close analytics prompt"].exists)
    }

    private func dismissShareSheet(_ shareSheet: XCUIElement, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        // The remote activity UI loads asynchronously. On newer iOS builds its
        // native Close button has a distinct accessibility identifier.
        let close = shareSheet.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "header.closeButton", "Close"
        )).firstMatch
        if close.wait(for: \.isHittable, toEqual: true, timeout: 5) {
            close.tap()
            if shareSheet.waitForNonExistence(timeout: 4) { return }
        }

        // The system can present the share UI as a popover with no Close
        // button. Tap its dismissal overlay above the live popover frame.
        // Retry the gesture once if it arrives during the presentation animation.
        let dismissRegion = app.otherElements["PopoverDismissRegion"].firstMatch
        for fraction in [0.70, 0.40] {
            guard shareSheet.exists, dismissRegion.exists else { break }
            let overlay = dismissRegion.frame
            let sheet = shareSheet.frame
            let gap = sheet.minY - overlay.minY
            guard overlay.height > 0, sheet.height > 0, gap > 44 else { break }
            dismissRegion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: gap * fraction / overlay.height)).tap()
            if shareSheet.waitForNonExistence(timeout: 4) { return }
        }

        // A bottom sheet may handle an interactive downward dismissal instead.
        if shareSheet.exists, shareSheet.isHittable {
            let start = shareSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06))
            let end = shareSheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 8),
                      "Expected the native iOS share sheet to dismiss", file: file, line: line)
    }

    private func makeSession(game: String, scores: [String], winners: Set<Int> = [], photo: Data? = nil) -> GameSession {
        let entries = zip(players, scores).enumerated().map { index, pair in
            Entry(playerID: pair.0.id, score: pair.1, isWinner: winners.contains(index))
        }
        return GameSession(game: game, date: Date(timeIntervalSince1970: 1_700_000_000), entries: entries,
                           rating: 4, notes: "Synthetic private rematch notes", photo: photo)
    }

    private func launch(journalWith session: GameSession, analytics: String? = nil) throws -> XCUIApplication {
        let app = XCUIApplication()
        let fixture = JournalData(players: players, sessions: [session])
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(fixture).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = analytics
        app.launch()
        return app
    }

    private func openSavedSession(_ session: GameSession, in app: XCUIApplication) {
        let saved = historyRow(for: session, in: app)
        XCTAssertTrue(saved.wait(for: \.isHittable, toEqual: true, timeout: 15), "Expected the saved session in History")
        saved.tap()
    }

    private func historyRow(for session: GameSession, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "history-session-\(session.id.uuidString)").firstMatch
    }

    private func openSessionFromAllSessions(_ session: GameSession, in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["All Sessions"].waitForExistence(timeout: 8))
        let saved = app.descendants(matching: .any)
            .matching(identifier: "all-sessions-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(saved.wait(for: \.isHittable, toEqual: true, timeout: 8))
        saved.tap()
    }

    private func openEditor(in app: XCUIApplication) {
        tapSessionAction("Edit", in: app)
        XCTAssertTrue(app.navigationBars["Edit session"].waitForExistence(timeout: 8))
    }

    private func editWinnerAndAssertReturnToHistory(_ session: GameSession, isWinner: Bool, in app: XCUIApplication) {
        openEditor(in: app)
        let winner = app.buttons["Winner for \(players[0].name)"]
        XCTAssertTrue(winner.wait(for: \.isHittable, toEqual: true, timeout: 8))
        winner.tap()
        app.tapSaveSession()

        XCTAssertTrue(app.tabBars.buttons["History"].wait(for: \.isSelected, toEqual: true, timeout: 8))
        assertSessionDetail(session.game, in: app)
        let result = isWinner ? "Winner" : "No winner recorded"
        XCTAssertTrue(app.staticTexts[result].waitForExistence(timeout: 8))
        assertBackReturnsToHistory(sessionCount: 1, in: app)
    }

    private func assertSessionDetail(_ game: String, in app: XCUIApplication) {
        let detail = app.navigationBars[game]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(detail.buttons["session-actions"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(detail.staticTexts[game].waitForExistence(timeout: 8))
    }

    private func assertBackReturnsToHistory(sessionCount: Int, in app: XCUIApplication) {
        app.returnToHistoryFromSession()
        let seeAll = sessionCount == 1 ? "See all 1 session" : "See all \(sessionCount) sessions"
        XCTAssertTrue(app.buttons[seeAll].exists)
    }

    private func openPreview(in app: XCUIApplication) {
        tapSessionAction("Share recap", in: app)
        XCTAssertTrue(app.images["recap-preview-image"].waitForExistence(timeout: 12), "Expected the rendered recap preview")
        let share = app.buttons["share-recap-image"]
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12), "Expected Share image in the recap preview")
    }

    private func tapSessionAction(_ title: String, in app: XCUIApplication) {
        app.openSessionActionsMenu()
        let action = app.buttons[title]
        XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 8), "Expected \(title) in session actions")
        action.tap()
    }

    private func attachPreview(_ app: XCUIApplication, named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func boardPhoto() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).jpegData(withCompressionQuality: 0.78) { context in
            UIColor(red: 0.40, green: 0.26, blue: 0.16, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))

            let graphics = context.cgContext
            graphics.translateBy(x: 200, y: 100)
            graphics.rotate(by: -.pi / 22)
            UIColor(red: 0.96, green: 0.88, blue: 0.67, alpha: 1).setFill()
            context.fill(CGRect(x: -162, y: -84, width: 324, height: 168))

            let colors = [
                UIColor(red: 0.42, green: 0.57, blue: 0.38, alpha: 1),
                UIColor(red: 0.84, green: 0.67, blue: 0.33, alpha: 1),
                UIColor(red: 0.35, green: 0.57, blue: 0.54, alpha: 1)
            ]
            for row in 0..<3 {
                for column in 0..<6 {
                    colors[(column + 2 * row) % colors.count].setFill()
                    let tile = CGRect(x: -149 + column * 50, y: -74 + row * 50, width: 46, height: 46)
                    UIBezierPath(roundedRect: tile, cornerRadius: 9).fill()
                }
            }
            for (rect, color) in [(CGRect(x: -88, y: -61, width: 25, height: 25), UIColor.systemOrange),
                                  (CGRect(x: 62, y: -11, width: 25, height: 25), UIColor.systemBlue),
                                  (CGRect(x: -38, y: 39, width: 25, height: 25), UIColor.systemRed)] {
                UIColor.black.withAlphaComponent(0.22).setFill()
                UIBezierPath(ovalIn: rect.offsetBy(dx: 2, dy: 4)).fill()
                color.setFill()
                UIBezierPath(ovalIn: rect).fill()
            }
        }
    }
}

@MainActor
extension XCUIApplication {
    func openSessionActionsMenu(file: StaticString = #filePath, line: UInt = #line) {
        let bar = navigationBars.containing(.button, identifier: "session-actions").firstMatch
        let button = bar.buttons["session-actions"].firstMatch
        guard button.waitForExistence(timeout: 12) else {
            XCTFail("Expected the session actions menu", file: file, line: line)
            return
        }
        if button.isHittable {
            button.tap()
            return
        }

        // iOS 18 nests this SwiftUI toolbar menu in another accessibility
        // element, so XCTest can see its button but reports it as unhittable.
        // Tap the identified button's on-screen center; callers still verify
        // that the expected menu item appears and exercise the real action.
        let frame = button.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard !frame.isEmpty, bar.frame.contains(center), self.frame.contains(center) else {
            XCTFail("Session actions menu is outside the visible navigation bar", file: file, line: line)
            return
        }
        coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: center.x - self.frame.minX, dy: center.y - self.frame.minY)).tap()
    }

    func tapSaveSession() {
        let editor = scrollViews["session-editor-scroll"]
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let save = editor.buttons["Save session"]
        for _ in 0..<4 where !save.isHittable {
            editor.swipeUp()
        }
        XCTAssertTrue(save.isHittable, "Expected Save session to be reachable by scrolling the editor")
        save.tap()
    }

    func returnToHistoryFromSession() {
        let detail = navigationBars.containing(.button, identifier: "session-actions").firstMatch
        let back = detail.buttons
            .matching(NSPredicate(format: "identifier != %@", "session-actions")).firstMatch
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 8))
        back.tap()
        XCTAssertTrue(buttons["Log game"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    }
}
