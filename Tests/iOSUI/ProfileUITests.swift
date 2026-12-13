import XCTest
import UIKit

@MainActor
final class ProfileUITests: XCTestCase {
    private let me = Player(name: "Robin Vale", isMe: true)

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testMeShowsActivityAndOpensUnfilteredSessions() throws {
        let app = try launch(journal: populatedJournal())
        let profile = app.navigationBars[me.name]
        let profileTitle = profile.staticTexts[me.name]
        let editName = profile.buttons["Edit name"]
        XCTAssertTrue(profileTitle.exists)
        XCTAssertTrue(editName.exists)
        XCTAssertEqual(profileTitle.frame.midY, editName.frame.midY, accuracy: 4)
        XCTAssertTrue(app.staticTexts["Sessions per week"].exists)
        assertWeeklyActivity(in: app, summary: "2 sessions over 12 weeks. 2 weeks with play. 1 session this week.")

        let games = profileElement("profile-most-played-game", in: app)
        let companions = profileElement("profile-most-played-with", in: app)
        XCTAssertTrue(games.label.contains("Frost Creek and Mossline Mill"))
        XCTAssertTrue(games.label.contains("2 sessions each"))
        XCTAssertTrue(companions.label.contains("Dara Field and Nico Maple"))
        XCTAssertTrue(companions.label.contains("2 sessions each"))

        let link = profileElement("profile-all-sessions", in: app)
        reveal(link, in: app)
        XCTAssertEqual(link.label, "See all sessions")
        XCTAssertEqual(link.value as? String, "5 logged sessions")
        link.tap()

        let browser = app.navigationBars["All Sessions"]
        XCTAssertTrue(browser.waitForExistence(timeout: 8))
        let browserTitle = browser.staticTexts["All Sessions"]
        let filters = browser.buttons["session-filters"]
        XCTAssertTrue(browserTitle.exists)
        XCTAssertTrue(filters.exists)
        XCTAssertEqual(browserTitle.frame.midY, filters.frame.midY, accuracy: 4)
        XCTAssertTrue(app.staticTexts["5 logged sessions"].exists)
        XCTAssertTrue(app.staticTexts["Juniper Post"].exists, "Expected the session without Me in the unfiltered list")
        browser.buttons.firstMatch.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        XCTAssertTrue(link.exists)
    }

    func testAccessibilityTextShowsDatedWeeksAndSummary() throws {
        let app = try launch(journal: populatedJournal(), textSize: .accessibilityExtraExtraExtraLarge)
        let played = app.buttons["profile.games-played"]
        let companions = app.buttons["Played with"]
        let rate = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Win rate")).firstMatch
        XCTAssertEqual(played.label, "Games played")
        XCTAssertEqual(played.value as? String, "4")
        XCTAssertEqual(companions.value as? String, "2")
        XCTAssertEqual(rate.value as? String, "—")
        XCTAssertGreaterThanOrEqual(played.frame.height, 44)
        XCTAssertGreaterThanOrEqual(companions.frame.height, 44)
        XCTAssertLessThan(played.frame.maxY, companions.frame.minY)
        XCTAssertLessThan(companions.frame.maxY, rate.frame.minY)

        let activity = profileElement("profile-weekly-activity", in: app)
        reveal(activity, in: app)
        assertWeeklyActivity(in: app, summary: "2 sessions over 12 weeks. 2 weeks with play. 1 session this week.")

        let weekRows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Week of "))
        XCTAssertEqual(weekRows.count, 12)
        XCTAssertEqual(weekRows.allElementsBoundByIndex.filter { $0.label.hasSuffix(", 0 sessions") }.count, 10)
        XCTAssertEqual(weekRows.allElementsBoundByIndex.last?.label.hasSuffix(", 1 session"), true)
    }

    func testEmptyProfileKeepsTheAllSessionsLink() throws {
        let app = try launch(journal: JournalData(players: [me]))
        assertWeeklyActivity(in: app, summary: "0 sessions over 12 weeks. 0 weeks with play. 0 sessions this week.")
        XCTAssertTrue(app.staticTexts["No sessions in this period."].exists)
        XCTAssertTrue(profileElement("profile-most-played-game", in: app).label.contains("No games played yet"))
        XCTAssertTrue(profileElement("profile-most-played-with", in: app).label.contains("No shared sessions yet"))

        let link = profileElement("profile-all-sessions", in: app)
        reveal(link, in: app)
        XCTAssertEqual(link.value as? String, "0 logged sessions")
        link.tap()
        XCTAssertTrue(app.navigationBars["All Sessions"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No sessions yet"].exists)
    }

    private func populatedJournal() -> JournalData {
        let dara = Player(name: "Dara Field")
        let nico = Player(name: "Nico Maple")
        let now = Date()
        let calendar = Calendar.current
        func play(_ title: String, daysAgo: Int, companion: Player) -> GameSession {
            GameSession(game: title, date: calendar.date(byAdding: .day, value: -daysAgo, to: now)!,
                        entries: [Entry(playerID: me.id), Entry(playerID: companion.id)])
        }
        return JournalData(players: [me, dara, nico], sessions: [
            play("Frost Creek", daysAgo: 0, companion: dara),
            play(" frost\t CREEK ", daysAgo: 14, companion: nico),
            play("Mossline Mill", daysAgo: 120, companion: nico),
            play("mossline mill", daysAgo: 132, companion: dara),
            GameSession(game: "Juniper Post", date: now.addingTimeInterval(60), entries: [Entry(playerID: dara.id)])
        ])
    }

    private func launch(journal: JournalData, textSize: UIContentSizeCategory = .large) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", textSize.rawValue]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        app.launch()
        addTeardownBlock { app.terminate() }

        let tab = app.tabBars.buttons["Me"]
        XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 10))
        tab.tap()
        XCTAssertTrue(app.navigationBars[me.name].waitForExistence(timeout: 8))
        return app
    }

    private func profileElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func assertWeeklyActivity(in app: XCUIApplication, summary: String, file: StaticString = #filePath, line: UInt = #line) {
        let activity = profileElement("profile-weekly-activity", in: app)
        XCTAssertTrue(activity.waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertEqual(activity.label, "Weekly activity", file: file, line: line)
        XCTAssertEqual(activity.value as? String, summary, file: file, line: line)
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }
}
