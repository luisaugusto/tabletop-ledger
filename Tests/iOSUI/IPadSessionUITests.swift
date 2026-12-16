import UIKit
import XCTest

@MainActor
final class IPadSessionUITests: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires an iPad Simulator")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #else
        throw XCTSkip("Uses a disposable iPad Simulator")
        #endif
    }

    private func launch() throws -> (XCUIApplication, GameSession) {
        let host = Player(name: "Robin", isMe: true)
        let guest = Player(name: "Rowan")
        let latest = GameSession(game: "Copper Canopy", date: Date.now.addingTimeInterval(-86400),
                                 entries: [Entry(playerID: host.id, score: "87", isWinner: true),
                                           Entry(playerID: guest.id, score: "80")],
                                 rating: 5, notes: "The last forest tile completed a trail across the board.")
        let older = GameSession(game: "Harbor Atlas", date: Date.now.addingTimeInterval(-4 * 86400),
                                entries: [Entry(playerID: host.id, score: "32"),
                                          Entry(playerID: guest.id, score: "35", isWinner: true)],
                                rating: 4, notes: "We tied on ships. The lighthouse made the difference.")
        let journal = JournalData(players: [host, guest], sessions: [older, latest])
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = String(decoding: try JSONEncoder().encode(journal), as: UTF8.self)
        app.launch()
        XCTAssertTrue(app.buttons["Log game"].wait(for: \.isHittable, toEqual: true, timeout: 15))
        return (app, older)
    }

    func testBrowseAndFilterAcrossRotation() throws {
        let (app, older) = try launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let detail = app.scrollViews["session-detail-scroll"]
        let recent = app.buttons["history-session-\(older.id.uuidString)"]
        recent.tap()
        XCTAssertTrue(detail.staticTexts[older.notes].waitForExistence(timeout: 8))
        capture("History")
        XCTAssertLessThanOrEqual(recent.frame.maxX, detail.staticTexts[older.notes].frame.minX)

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertTrue(recent.isSelected)
        XCTAssertTrue(detail.staticTexts[older.notes].exists)
        app.buttons["open-all-sessions"].tap()
        let count = app.staticTexts["session-result-count"]
        XCTAssertTrue(count.wait(for: \.label, toEqual: "2 logged sessions", timeout: 8))
        XCTAssertLessThanOrEqual(count.frame.maxX, detail.staticTexts[older.notes].frame.minX)
        app.buttons["session-filters"].tap()
        app.buttons["edit-filter-outcome"].tap()
        app.buttons["Wins"].tap()
        app.buttons["apply-session-filters"].tap()
        XCTAssertTrue(count.wait(for: \.label, toEqual: "1 of 2 sessions", timeout: 8))
        XCTAssertTrue(app.navigationBars["Copper Canopy"].waitForExistence(timeout: 8))
        XCTAssertFalse(detail.staticTexts[older.notes].exists)
        capture("Filtered")
        app.buttons["clear-session-filters"].tap()
        app.buttons["all-sessions-session-\(older.id.uuidString)"].tap()
        XCTAssertTrue(detail.staticTexts[older.notes].waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, "2 logged sessions")
    }

    func testLogEditAndReopenLocally() throws {
        let (app, older) = try launch()
        defer { app.terminate() }
        app.buttons["Log game"].tap()
        let name = app.textFields["Game name"]
        XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 8))
        name.tap()
        name.typeText("River Market\n")
        let winner = app.buttons["Winner for Robin"]
        XCTAssertGreaterThan(winner.frame.minX, name.frame.maxX)
        capture("Editor")
        app.tapSaveSession()
        let saved = app.navigationBars["River Market"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        app.openSessionActionsMenu()
        app.buttons["Edit"].tap()
        XCTAssertTrue(winner.wait(for: \.isHittable, toEqual: true, timeout: 8))
        winner.tap()
        app.tapSaveSession()
        let detail = app.scrollViews["session-detail-scroll"]
        XCTAssertTrue(detail.staticTexts["Winner"].waitForExistence(timeout: 8))

        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"] = nil
        app.launch()
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        XCTAssertTrue(detail.staticTexts["Winner"].exists)
        app.buttons["history-session-\(older.id.uuidString)"].tap()
        XCTAssertTrue(detail.staticTexts[older.notes].waitForExistence(timeout: 8))
        app.buttons["Full stats"].tap()
        let all = app.buttons["profile-all-sessions"]
        XCTAssertTrue(all.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(all.value as? String, "3 logged sessions")
        capture("Me")
        all.tap()
        XCTAssertTrue(app.staticTexts["session-result-count"].wait(for: \.label, toEqual: "3 logged sessions", timeout: 8))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
