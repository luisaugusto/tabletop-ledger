import UIKit
import XCTest

@MainActor
final class HistoryOverviewUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testOverviewAndNavigation() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let me = Player(name: "Avery Sage", isMe: true)
        let guests = (1...5).map { Player(name: "Synthetic guest \($0)") }
        let olderGuest = Player(name: "Synthetic older guest")
        let titles = ["Copper Canopy", "Saffron Express", "Larkspur Post", "Mirror Tides",
                      "Treetop Tales", "Foxglove Pond", "Ribbon Reefs", "Copper Canopy",
                      " copper   canopy ", "Static Skies", "Pine Hollow", "Harbor Atlas"]
        let daysAgo = [1, 2, 3, 5, 8, 12, 16, 29, 29, 37, 44, 55]
        let boundaryNote = "First day of the window."
        let sessions = try titles.enumerated().map { index, title in
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo[index], to: today))
            let start = calendar.startOfDay(for: day)
            let date = index == 8 ? start.addingTimeInterval(-1) : start
            let guest = index == 9 ? olderGuest : guests[(index == 8 ? 7 : index) % guests.count]
            var entries = [Entry(playerID: me.id, isWinner: index < 4)]
            if index != 0 {
                entries.append(Entry(playerID: guest.id, isWinner: [4, 5, 8].contains(index)))
            }
            return GameSession(game: title, date: date, entries: entries, notes: index == 7 ? boundaryNote : "")
        }
        let journal = JournalData(players: [me, olderGuest] + guests, sessions: sessions.reversed())
        let app = try launch(journal)
        defer { app.terminate() }

        let fullStats = app.buttons["Full stats"]
        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertGreaterThanOrEqual(fullStats.frame.height, 44)

        let played = app.buttons["Games played"]
        let companions = app.buttons["Played with"]
        let rate = metric("Win rate", in: app)
        XCTAssertEqual(played.value as? String, "8")
        XCTAssertEqual(companions.value as? String, "5")
        XCTAssertEqual(rate.value as? String, "67%")
        XCTAssertGreaterThanOrEqual(played.frame.height, 44)
        XCTAssertGreaterThanOrEqual(companions.frame.height, 44)
        XCTAssertEqual(played.frame.width, companions.frame.width, accuracy: 1)
        XCTAssertEqual(played.frame.height, companions.frame.height, accuracy: 1)
        XCTAssertEqual(played.frame.minY, companions.frame.minY, accuracy: 1)
        XCTAssertEqual(played.frame.minY, rate.frame.minY, accuracy: 1)
        XCTAssertLessThan(played.frame.minX, companions.frame.minX)
        XCTAssertLessThan(companions.frame.minX, rate.frame.minX)
        XCTAssertFalse(app.buttons["Win rate"].exists)

        let boundarySession = sessions[7]
        verifyScopedGames(in: app, boundarySession: boundarySession)
        verifyScopedPlayers(in: app, companion: guests[2], olderGuest: olderGuest, boundarySession: boundarySession)

        let playersTab = app.tabBars.buttons["Players"]
        playersTab.tap()
        XCTAssertTrue(playersTab.isSelected)
        XCTAssertTrue(app.staticTexts[olderGuest.name].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Last 30 days"].exists)
        app.tabBars.buttons["History"].tap()
        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 8))

        let recent = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "history-session-"))
        let expectedIdentifiers = sessions.prefix(3).map { "history-session-\($0.id.uuidString)" }
        XCTAssertEqual(recent.allElementsBoundByIndex.map(\.identifier), expectedIdentifiers)
        XCTAssertTrue(recent.element(boundBy: 0).label.hasSuffix("1 player"))
        XCTAssertTrue(recent.element(boundBy: 1).label.hasSuffix("2 players"))
        recent.element(boundBy: 0).tap()

        let detail = app.navigationBars[titles[0]]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(detail.staticTexts[titles[0]].exists)
        XCTAssertFalse(app.scrollViews.staticTexts[titles[0]].exists)
        detail.buttons["Back"].tap()

        let seeAll = app.buttons["See all 12 sessions"]
        XCTAssertTrue(seeAll.wait(for: \.isHittable, toEqual: true, timeout: 8))
        seeAll.tap()
        let allSessions = app.navigationBars["All Sessions"]
        XCTAssertTrue(allSessions.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["12 logged sessions"].exists)
        let oldest = app.staticTexts[titles[titles.count - 1]]
        for _ in 0..<4 where !oldest.isHittable { app.swipeUp() }
        XCTAssertTrue(oldest.isHittable)
        allSessions.buttons["Back"].tap()

        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 8))
        fullStats.tap()
        XCTAssertTrue(app.staticTexts["All time"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Me"].isSelected)
        app.tabBars.buttons["History"].tap()

        let logGame = app.buttons["Log game"]
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))
        logGame.tap()
        XCTAssertTrue(app.navigationBars["Log a game"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Remove \(me.name)"].exists)
    }

    func testFullStatsReturnsToProfileRoot() throws {
        let me = Player(name: "Avery Sage", isMe: true)
        let session = GameSession(game: "Copper Canopy", entries: [Entry(playerID: me.id)])
        let app = try launch(JournalData(players: [me], sessions: [session]))
        defer { app.terminate() }

        let fullStats = app.buttons["Full stats"]
        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 15))
        let meTab = app.tabBars.buttons["Me"]
        let historyTab = app.tabBars.buttons["History"]
        meTab.tap()
        let profile = app.navigationBars[me.name]
        XCTAssertTrue(profile.waitForExistence(timeout: 8))

        let allSessions = app.descendants(matching: .any).matching(identifier: "profile-all-sessions").firstMatch
        for _ in 0..<6 where !allSessions.isHittable { app.swipeUp() }
        XCTAssertTrue(allSessions.isHittable)
        allSessions.tap()
        XCTAssertTrue(app.navigationBars["All Sessions"].waitForExistence(timeout: 8))

        let sessionRow = app.descendants(matching: .any)
            .matching(identifier: "all-sessions-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(sessionRow.wait(for: \.isHittable, toEqual: true, timeout: 8))
        sessionRow.tap()
        let detail = app.navigationBars[session.game]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))

        historyTab.tap()
        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 8))
        meTab.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 8))

        historyTab.tap()
        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 8))
        fullStats.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["All time"].wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(meTab.isSelected)
    }

    func testEmptyOverviewAtAccessibilitySize() throws {
        let app = try launch(JournalData(), contentSize: .accessibilityMedium)
        defer { app.terminate() }

        let heading = app.staticTexts["Last 30 days"]
        XCTAssertTrue(heading.waitForExistence(timeout: 15))
        let fullStats = app.buttons["Full stats"]
        let played = app.buttons["Games played"]
        let companions = app.buttons["Played with"]
        let rate = metric("Win rate", in: app)
        XCTAssertEqual(played.value as? String, "0")
        XCTAssertEqual(companions.value as? String, "0")
        XCTAssertEqual(rate.value as? String, "—")
        XCTAssertLessThan(heading.frame.maxY, fullStats.frame.minY)
        XCTAssertLessThan(played.frame.maxY, companions.frame.minY)
        XCTAssertLessThan(companions.frame.maxY, rate.frame.minY)
        XCTAssertTrue(app.staticTexts["No sessions yet"].exists)
        XCTAssertTrue(app.buttons["See all 0 sessions"].exists)

        XCTAssertTrue(played.isHittable)
        played.tap()
        let games = app.navigationBars["Games Played"]
        XCTAssertTrue(games.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertTrue(app.staticTexts["No games yet"].exists)
        games.buttons.firstMatch.tap()
        for _ in 0..<3 where !companions.isHittable { app.swipeUp() }
        XCTAssertTrue(companions.isHittable)
        companions.tap()
        XCTAssertTrue(app.navigationBars["Players"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertTrue(app.staticTexts["Your gaming circle"].exists)
    }

    private func verifyScopedGames(in app: XCUIApplication, boundarySession: GameSession) {
        let tile = app.buttons["Games played"]
        tile.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.2)).tap()
        let games = app.navigationBars["Games Played"]
        XCTAssertTrue(games.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertTrue(app.staticTexts["7 titles"].exists)
        XCTAssertFalse(app.buttons["game.static skies"].exists)

        let copper = app.buttons["game.copper canopy"]
        XCTAssertEqual(copper.value as? String, "2 sessions, 100% win rate")
        copper.tap()
        let history = app.navigationBars["Copper Canopy"]
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["2 sessions, 100% win rate"].exists)
        let rows = app.buttons.matching(identifier: "game-session")
        XCTAssertEqual(rows.allElementsBoundByIndex.compactMap { $0.value as? String },
                       ["1 player, Win", "2 players, No winner recorded"])
        rows.element(boundBy: 1).tap()
        let detail = app.navigationBars[boundarySession.game]
        XCTAssertTrue(detail.buttons["session-actions"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts[boundarySession.notes].exists)
        detail.buttons.firstMatch.tap()
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 8))
        history.buttons.firstMatch.tap()
        games.buttons.firstMatch.tap()
        XCTAssertTrue(tile.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
    }

    private func verifyScopedPlayers(in app: XCUIApplication, companion: Player, olderGuest: Player,
                                     boundarySession: GameSession) {
        let tile = app.buttons["Played with"]
        XCTAssertTrue(tile.isHittable)
        tile.tap()
        let players = app.navigationBars["Players"]
        XCTAssertTrue(players.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertFalse(app.staticTexts[olderGuest.name].exists)

        let row = app.cells.containing(.staticText, identifier: companion.name).firstMatch
        XCTAssertTrue(row.staticTexts["2 games together"].exists)
        row.tap()
        let player = app.navigationBars[companion.name]
        XCTAssertTrue(player.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Last 30 days"].exists)
        XCTAssertEqual(metric("Games played", in: app).value as? String, "2")
        XCTAssertEqual(metric("Win rate", in: app).value as? String, "0%")
        XCTAssertTrue(app.staticTexts["You won 1 · \(companion.name) won 0"].exists)
        XCTAssertFalse(app.buttons["player.games-played"].exists)
        XCTAssertFalse(app.buttons["Played with"].exists)

        let sessions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "player-session-"))
        let boundary = sessions["player-session-\(boundarySession.id.uuidString)"]
        for _ in 0..<4 where !boundary.isHittable { app.swipeUp() }
        XCTAssertTrue(boundary.isHittable)
        XCTAssertEqual(sessions.count, 2)
        boundary.tap()
        let detail = app.navigationBars[boundarySession.game]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts[boundarySession.notes].exists)
        detail.buttons.firstMatch.tap()
        player.buttons.firstMatch.tap()
        players.buttons.firstMatch.tap()
        XCTAssertTrue(tile.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
    }

    private func metric(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    private func launch(_ journal: JournalData, contentSize: UIContentSizeCategory = .large) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", contentSize.rawValue]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        app.launch()
        return app
    }
}
