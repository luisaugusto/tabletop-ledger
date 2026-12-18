import XCTest
import UIKit

@MainActor
final class ProfileUITests: XCTestCase {
    private let me = Player(name: "Robin Vale", isMe: true)

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPreviewRecapFeed() throws {
        let app = try makeApp(journal: JournalData(players: [me]))
        app.launchEnvironment["TABLETOP_LEDGER_TEST_FEED"] = "1"
        app.launch()
        openMe(in: app)
        openSettings(in: app)
        app.buttons["preview-recap-feeds"].tap()

        func capture(_ name: String) {
            let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        let inbox = app.segmentedControls.buttons["Inbox"]
        let hosting = app.segmentedControls.buttons["Hosting"]
        let future = app.staticTexts["Harbor Lights"]
        XCTAssertTrue(app.staticTexts["Lantern Grove"].waitForExistence(timeout: 8))
        XCTAssertFalse(future.exists)
        XCTAssertFalse(app.buttons["Remove"].exists)

        hosting.tap()
        app.buttons["Share Harbor Lights"].tap()
        XCTAssertTrue(future.waitForExistence(timeout: 5))
        app.buttons["Add 5 to Fern"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Undo correction"].waitForExistence(timeout: 5))
        capture("feed-host")

        inbox.tap()
        XCTAssertTrue(future.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Remove"].exists)
        app.buttons["Record fields"].firstMatch.tap()
        let fields = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "fern = 41")).firstMatch
        XCTAssertTrue(fields.waitForExistence(timeout: 5))
        capture("feed-inbox")

        hosting.tap()
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(future.waitForNonExistence(timeout: 5))
        inbox.tap()
        XCTAssertTrue(app.staticTexts["Lantern Grove"].waitForExistence(timeout: 5))
        XCTAssertFalse(future.exists)

        hosting.tap()
        let revoke = app.buttons["Revoke feed"]
        reveal(revoke, in: app)
        revoke.tap()
        app.alerts.buttons["Revoke"].tap()
        inbox.tap()
        XCTAssertTrue(app.staticTexts["Inbox is empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Lantern Grove"].exists)

        hosting.tap()
        app.buttons["New private feed"].tap()
        let address = app.alerts.textFields["Apple Account email"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.typeText("guest@example.invalid")
        app.alerts.buttons["Authorize guest"].tap()
        let open = app.buttons["Open sample link"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Share Lantern Grove"].exists)
        open.tap()
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.staticTexts["Inbox is empty"].waitForExistence(timeout: 5))

        hosting.tap()
        open.tap()
        XCTAssertTrue(app.buttons["Accept feed"].waitForExistence(timeout: 5))
        capture("feed-consent")
        app.buttons["Accept feed"].tap()
        XCTAssertTrue(app.staticTexts["No recaps shared yet."].waitForExistence(timeout: 5))
        hosting.tap()
        app.buttons["Share Lantern Grove"].tap()
        inbox.tap()
        XCTAssertTrue(app.staticTexts["Lantern Grove"].waitForExistence(timeout: 5))
        app.buttons["Leave feed"].tap()
        app.alerts.buttons["Leave"].tap()
        XCTAssertTrue(app.staticTexts["Inbox is empty"].waitForExistence(timeout: 5))
    }

    func testMeShowsActivityAndOpensUnfilteredSessions() throws {
        let app = try launch(journal: populatedJournal())
        let profile = app.navigationBars[me.name]
        let profileTitle = profile.staticTexts[me.name]
        let settings = profile.buttons["profile-settings"]
        XCTAssertTrue(profileTitle.exists)
        XCTAssertTrue(settings.exists)
        XCTAssertEqual(settings.label, "Settings")
        XCTAssertEqual(profileTitle.frame.midY, settings.frame.midY, accuracy: 4)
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

        openSettings(in: app)
        XCTAssertFalse(app.switches["share-usage-analytics"].exists)
        XCTAssertTrue(app.links["Privacy Policy"].isHittable)
        let editName = app.buttons["settings-display-name"]
        XCTAssertTrue(editName.isHittable)
        XCTAssertEqual(editName.value as? String, me.name)
        editName.tap()
        let rename = app.alerts["Your name"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        let name = rename.textFields["Name"]
        XCTAssertEqual(name.value as? String, me.name)
        // The alert focuses its text field. Tapping it again can open the edit menu over Save.
        let newName = "Robin Reed"
        let draft = "  \(newName)  "
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: me.name.count) + draft)
        let draftEntered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", draft), object: name)
        wait(for: [draftEntered], timeout: 5)

        let save = rename.buttons["Save"]
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 5))
        save.tap()
        XCTAssertTrue(rename.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editName.value as? String, newName)
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars[newName].waitForExistence(timeout: 8))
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

    func testExpandedAnalyticsConsentFromHistoryAndSettings() throws {
        let app = try makeApp(journal: JournalData(players: [me]))
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = "consent"
        app.launchEnvironment["TABLETOP_LEDGER_TEST_LEGACY_OPT_IN"] = "1"
        app.launch()

        let title = app.staticTexts["Share analytics?"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["App usage"].exists)
        let adoptionDisclosure = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                             "iCloud Sync is on", "ever changed your display name")
        XCTAssertTrue(app.staticTexts.matching(adoptionDisclosure).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Diagnostics"].exists)
        XCTAssertTrue(app.staticTexts["Excluded from analytics"].exists)
        XCTAssertFalse(app.buttons["Log game"].isHittable)
        let share = app.buttons["Share analytics"]
        let skip = app.buttons["Skip for now"]
        for control in [app.links["Privacy Policy"], share, skip] {
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
        }
        XCTAssertLessThan(skip.frame.maxY, title.frame.minY)
        XCTAssertLessThanOrEqual(title.frame.minY - skip.frame.maxY, 24)
        XCTAssertLessThanOrEqual(app.frame.maxY - share.frame.maxY, 64)
        XCTAssertGreaterThan(skip.frame.minX, app.frame.midX)
        XCTAssertGreaterThan(share.frame.width, skip.frame.width)
        XCTAssertGreaterThan(share.frame.height, skip.frame.height)
        try app.performAccessibilityAudit()
        share.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))

        app.launch()
        openMe(in: app)
        let toggle = app.switches["share-usage-analytics"]
        XCTAssertFalse(toggle.exists)
        openSettings(in: app)
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.label, "Share usage analytics")
        XCTAssertEqual(toggle.value as? String, "1")
        toggleAnalytics(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(app.links["Privacy Policy"].isHittable)
        let explanation = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "diagnostics", "journal contents")
        XCTAssertTrue(app.staticTexts.matching(explanation).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(adoptionDisclosure).firstMatch.exists)
        toggleAnalytics(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
    }

    func testAnalyticsSheetResistsSwipeAndSkipKeepsSharingOff() throws {
        let app = try makeApp(journal: JournalData(players: [me]))
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = "consent"
        app.launch()

        let title = app.staticTexts["Share analytics?"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Sheet Grabber"].exists)
        let skip = app.buttons["Skip for now"]
        let logGame = app.buttons["Log game"]
        // Drag the sheet header beside Skip, outside the scrolling disclosure.
        let header = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: skip.frame.midY / app.frame.height))
        header.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(title.isHittable)
        XCTAssertTrue(skip.isHittable)
        XCTAssertFalse(logGame.isHittable)

        skip.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.staticTexts["Recent sessions"].isHittable)
        logGame.tap()
        let editor = app.navigationBars["Log a game"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.buttons["Cancel"].tap()
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(title.exists)

        app.launch()
        XCTAssertTrue(logGame.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertFalse(title.exists)
        openMe(in: app)
        openSettings(in: app)
        let toggle = app.switches["share-usage-analytics"]
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testDeclineAndPolicyLinkAtAccessibilityTextSize() throws {
        let app = try makeApp(journal: JournalData(players: [me]), textSize: .accessibilityExtraExtraExtraLarge)
        app.launchEnvironment["TABLETOP_LEDGER_TEST_ANALYTICS"] = "consent"
        app.launch()

        let title = app.staticTexts["Share analytics?"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let skip = app.buttons["Skip for now"]
        XCTAssertTrue(skip.isHittable)
        let skipY = skip.frame.midY
        reveal(app.links["Privacy Policy"], in: app)
        reveal(app.buttons["Share analytics"], in: app)
        XCTAssertTrue(skip.isHittable)
        XCTAssertEqual(skip.frame.midY, skipY, accuracy: 1)
        skip.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        openMe(in: app)
        openSettings(in: app)
        let toggle = app.switches["share-usage-analytics"]
        reveal(toggle, in: app)
        XCTAssertEqual(toggle.value as? String, "0")
        reveal(app.links["Privacy Policy"], in: app)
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
        let app = try makeApp(journal: journal, textSize: textSize)
        app.launch()
        openMe(in: app)
        return app
    }

    private func makeApp(journal: JournalData, textSize: UIContentSizeCategory = .large) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", textSize.rawValue]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(journal).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        addTeardownBlock { app.terminate() }
        return app
    }

    private func openMe(in app: XCUIApplication) {
        let tab = app.tabBars.buttons["Me"]
        XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 10))
        tab.tap()
        XCTAssertTrue(app.navigationBars[me.name].waitForExistence(timeout: 8))
    }

    private func openSettings(in app: XCUIApplication) {
        let gear = app.navigationBars[me.name].buttons["profile-settings"]
        XCTAssertTrue(gear.wait(for: \.isHittable, toEqual: true, timeout: 5))
        gear.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
    }

    private func toggleAnalytics(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch
        (control.exists ? control : toggle).tap()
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
