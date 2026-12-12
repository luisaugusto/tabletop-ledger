import XCTest

@MainActor
final class GamesPlayedUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testProfileShowsGameTotalsAndOpensSessionHistory() throws {
        let app = try launch(with: populatedJournal())
        let profileLink = app.buttons["profile.games-played"]
        XCTAssertFalse(profileLink.exists)
        app.tabBars.buttons["Me"].tap()
        XCTAssertTrue(profileLink.waitForExistence(timeout: 5))
        XCTAssertEqual(profileLink.value as? String, "7")
        attach("GH28-Profile", from: app)
        profileLink.tap()

        let games = app.navigationBars["Games Played"]
        XCTAssertTrue(games.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["4 titles"].exists)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "game."))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.label),
                       ["Amber Canal", "Glacier Loom", "Moonseed Post", "Quartz Bridge"])
        let glacier = app.buttons["game.glacier loom"]
        XCTAssertEqual(app.buttons["game.amber canal"].value as? String, "1 session, 100% win rate")
        XCTAssertEqual(glacier.value as? String, "5 sessions, 67% win rate")
        XCTAssertEqual(app.buttons["game.moonseed post"].value as? String, "2 sessions, No decided sessions")
        XCTAssertEqual(app.buttons["game.quartz bridge"].value as? String, "1 session, 0% win rate")
        attach("GH28-Games-Played", from: app)
        glacier.tap()

        let history = app.navigationBars["Glacier Loom"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["5 sessions, 67% win rate"].exists)
        let sessions = app.buttons.matching(identifier: "game-session").allElementsBoundByIndex
        XCTAssertEqual(sessions.map(\.label), ["Jul 25, 2025", "Jul 20, 2025", "Jul 18, 2025", "Jul 12, 2025", "Jul 8, 2025"])
        XCTAssertEqual(sessions.compactMap { $0.value as? String }, [
            "3 players, Win", "2 players, Loss", "2 players, No winner recorded", "2 players, Shared win", "1 player, Winner recorded"
        ])
        attach("GH28-Game-History", from: app)
        sessions[0].tap()

        let detail = app.navigationBars["Glacier Loom"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(detail.buttons["session-actions"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Players & scores"].exists)
        XCTAssertTrue(app.staticTexts["47"].exists)
        XCTAssertTrue(app.staticTexts["Pax Hollow"].exists)
        XCTAssertTrue(app.staticTexts["Finished the ice circuit."].exists)
        attach("GH28-Session-Detail", from: app)

        detail.buttons.firstMatch.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(identifier: "game-session").firstMatch.waitForExistence(timeout: 5))
        history.buttons.firstMatch.tap()
        XCTAssertTrue(games.waitForExistence(timeout: 5))
        games.buttons.firstMatch.tap()
        XCTAssertTrue(profileLink.waitForExistence(timeout: 5))
    }

    func testEmptyLedgerStillOpensGamesPlayed() throws {
        let app = try launch(with: JournalData())
        app.tabBars.buttons["Me"].tap()
        let profileLink = app.buttons["profile.games-played"]
        XCTAssertTrue(profileLink.waitForExistence(timeout: 5))
        XCTAssertEqual(profileLink.value as? String, "0")
        profileLink.tap()

        XCTAssertTrue(app.navigationBars["Games Played"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No games yet"].exists)
        XCTAssertTrue(app.staticTexts["Games appear here after you log a session."].exists)
        attach("GH28-Empty-Games", from: app)
    }

    func testAccessibilityTextSizeKeepsLongTitlesAndRowDetailsReadable() throws {
        let me = Player(name: "Rowan Vale", isMe: true)
        let title = "The Winter Survey of the Floating Harbors"
        let session = GameSession(game: title, entries: [Entry(playerID: me.id)])
        let app = try launch(with: JournalData(players: [me], sessions: [session]),
                             arguments: ["--test-accessibility-text-size"])
        app.tabBars.buttons["Me"].tap()
        app.buttons["profile.games-played"].tap()

        let game = app.buttons["game.the winter survey of the floating harbors"]
        XCTAssertTrue(game.waitForExistence(timeout: 5))
        attach("GH28-Games-Played-Accessibility", from: app)
        XCTAssertGreaterThan(game.frame.height, 150)
        XCTAssertEqual(game.label, title)
        XCTAssertEqual(game.value as? String, "1 session, No decided sessions")
        game.tap()

        let row = app.buttons["game-session"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        attach("GH28-Game-History-Accessibility", from: app)
        XCTAssertGreaterThan(row.frame.height, 120)
        XCTAssertEqual(row.value as? String, "1 player, No winner recorded")
        row.tap()

        let detail = app.navigationBars[title]
        XCTAssertTrue(detail.buttons["session-actions"].waitForExistence(timeout: 5))
        XCTAssertEqual(detail.staticTexts[title].label, title)
        attach("GH83-Session-Detail-Long-Title", from: app)
    }

    func testHistoryUpdatesWhenTheLastSessionChangesTitle() throws {
        let me = Player(name: "Rowan Vale", isMe: true)
        let title = "Thimble Reef"
        let session = GameSession(game: title, entries: [Entry(playerID: me.id)])
        let app = try launch(with: JournalData(players: [me], sessions: [session]))
        app.tabBars.buttons["Me"].tap()
        app.buttons["profile.games-played"].tap()
        let originalGame = app.buttons["game.thimble reef"]
        XCTAssertTrue(originalGame.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 title"].exists)
        originalGame.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
        app.buttons["game-session"].tap()

        let editedTitle = "Thimble Reef Relay"
        let actions = app.buttons["session-actions"]
        XCTAssertTrue(actions.wait(for: \.isHittable, toEqual: true, timeout: 8))
        actions.tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        edit.tap()
        let name = app.textFields["Game name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(" Relay")
        XCTAssertEqual(name.value as? String, editedTitle)
        let save = app.buttons["Save session"]
        for _ in 0..<5 where !save.isHittable { app.swipeUp() }
        save.tap()

        let detail = app.navigationBars[editedTitle]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(detail.staticTexts[editedTitle].exists)
        detail.buttons.firstMatch.tap()
        let history = app.navigationBars["Session History"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No sessions for this game"].exists)
        XCTAssertTrue(app.staticTexts["Sessions with this title will appear here."].exists)
        attach("GH28-Empty-History", from: app)

        history.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["game.thimble reef relay"].waitForExistence(timeout: 5))
        XCTAssertFalse(originalGame.exists)
    }

    private func launch(with journal: JournalData, arguments: [String] = []) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = String(decoding: try JSONEncoder().encode(journal), as: UTF8.self)
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Me"].waitForExistence(timeout: 10))
        return app
    }

    private func attach(_ name: String, from app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func populatedJournal() -> JournalData {
        let me = Player(name: "Rowan Vale", isMe: true)
        let friend = Player(name: "Pax Hollow")
        let guest = Player(name: "Juniper Fen")
        let myWin = Entry(playerID: me.id, score: "47", isWinner: true)
        let friendWin = Entry(playerID: friend.id, score: "47", isWinner: true)
        let myEntry = Entry(playerID: me.id)
        let friendEntry = Entry(playerID: friend.id)

        func session(_ game: String, _ day: Int, _ entries: [Entry], notes: String = "") -> GameSession {
            let date = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt,
                                      year: 2025, month: 7, day: day, hour: 12).date!
            return GameSession(game: game, date: date, entries: entries, notes: notes)
        }

        return JournalData(players: [me, friend, guest], sessions: [
            session("Quartz Bridge", 22, [myEntry, friendWin]),
            session("Glacier Loom", 25, [myWin, friendEntry, Entry(playerID: guest.id)], notes: "Finished the ice circuit."),
            session("  glacier\t loom  ", 20, [myEntry, friendWin]),
            session("Moonseed Post", 6, [friendWin]),
            session("GLACIER   LOOM", 18, [myEntry, friendEntry]),
            session("Glacier Loom", 12, [myWin, friendWin]),
            session("Moonseed Post", 23, [myEntry, friendEntry]),
            session("glacier loom", 8, [friendWin]),
            session("Amber Canal", 10, [myWin])
        ])
    }
}
