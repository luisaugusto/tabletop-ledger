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
        let titles = ["Copper Canopy", "Saffron Express", "Larkspur Post", "Mirror Tides",
                      "Treetop Tales", "Foxglove Pond", "Ribbon Reefs", "Paper Orchard",
                      "Cedar Circuit", "Static Skies", "Pine Hollow", "Harbor Atlas"]
        let daysAgo = [1, 2, 3, 5, 8, 12, 16, 20, 30, 37, 44, 55]
        let sessions = try titles.enumerated().map { index, title in
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo[index], to: today))
            let guest = guests[index % guests.count]
            var entries = [Entry(playerID: me.id, isWinner: index < 4)]
            if index != 0 { entries.append(Entry(playerID: guest.id, isWinner: index == 4 || index == 5)) }
            return GameSession(game: title, date: date, entries: entries)
        }
        let journal = JournalData(players: [me] + guests, sessions: sessions.reversed())
        let app = try launch(journal)
        defer { app.terminate() }

        let fullStats = app.buttons["Full stats"]
        XCTAssertTrue(fullStats.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertGreaterThanOrEqual(fullStats.frame.height, 44)

        let played = metric("Games played", in: app)
        let companions = metric("Played with", in: app)
        let rate = metric("Win rate", in: app)
        XCTAssertEqual(played.value as? String, "8")
        XCTAssertEqual(companions.value as? String, "5")
        XCTAssertEqual(rate.value as? String, "67%")
        XCTAssertEqual(played.frame.minY, rate.frame.minY, accuracy: 1)
        XCTAssertLessThan(played.frame.minX, companions.frame.minX)
        XCTAssertLessThan(companions.frame.minX, rate.frame.minX)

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
        let played = metric("Games played", in: app)
        let companions = metric("Played with", in: app)
        let rate = metric("Win rate", in: app)
        XCTAssertEqual(played.value as? String, "0")
        XCTAssertEqual(companions.value as? String, "0")
        XCTAssertEqual(rate.value as? String, "—")
        XCTAssertLessThan(heading.frame.maxY, fullStats.frame.minY)
        XCTAssertLessThan(played.frame.maxY, companions.frame.minY)
        XCTAssertLessThan(companions.frame.maxY, rate.frame.minY)
        XCTAssertTrue(app.staticTexts["No sessions yet"].exists)
        XCTAssertTrue(app.buttons["See all 0 sessions"].exists)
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
