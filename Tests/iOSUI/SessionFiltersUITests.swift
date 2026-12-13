import XCTest

@MainActor
final class SessionFiltersUITests: XCTestCase {
    func testCombinesDraftFiltersAndRecoversFromNoMatches() throws {
        continueAfterFailure = false
        let me = Player(name: "Test Host", isMe: true)
        let guest = Player(name: "Ivy Moss")
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let myWin = Entry(playerID: me.id, isWinner: true)
        let guestWin = Entry(playerID: guest.id, isWinner: true)
        let shared = GameSession(game: "Cobalt Orchard", date: today, entries: [myWin, guestWin], notes: "A shared victory")
        let journal = JournalData(players: [me, guest], sessions: [
            shared,
            GameSession(game: " cobalt  orchard ", date: yesterday, entries: [myWin, guestWin]),
            GameSession(game: "Cobalt Orchard", date: today, entries: [myWin]),
            GameSession(game: "Cobalt Orchard", date: today, entries: [Entry(playerID: me.id), Entry(playerID: guest.id)]),
            GameSession(game: "Cobalt Orchard", date: today, entries: [guestWin]),
            GameSession(game: "Blue Trestle", date: today, entries: [Entry(playerID: me.id), guestWin])
        ])

        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = try JSONEncoder().encode(journal).base64EncodedString()
        app.launch()
        defer { app.terminate() }

        let allSessions = app.buttons["open-all-sessions"]
        XCTAssertTrue(allSessions.waitForExistence(timeout: 12))
        if !allSessions.isHittable { app.swipeUp() }
        tap(allSessions)
        let resultCount = app.staticTexts["session-result-count"]
        let filters = app.buttons["session-filters"]
        let apply = app.buttons["apply-session-filters"]
        let reset = app.buttons["reset-draft-filters"]
        let clear = app.buttons["clear-session-filters"]
        assertLabel("6 logged sessions", on: resultCount)
        assertLabel("Filter sessions", on: filters)
        let initialFilterValue = filters.value as? String
        XCTAssertFalse(clear.exists)

        tap(filters)
        assertLabel("Show 6 sessions", on: apply)
        XCTAssertFalse(reset.isEnabled)
        tap(app.buttons["edit-filter-game"])
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("orchard")
        XCTAssertTrue(app.buttons["Blue Trestle"].waitForNonExistence(timeout: 5))
        tap(app.buttons["Cobalt Orchard"])
        assertLabel("Show 5 sessions", on: apply)

        tap(app.buttons["edit-filter-outcome"])
        tap(app.buttons["Wins"])
        assertLabel("Show 3 sessions", on: apply)

        tap(app.buttons["edit-filter-player"])
        tap(app.buttons["Ivy Moss"])
        assertLabel("Show 2 sessions", on: apply)

        let editDate = app.buttons["edit-filter-date"]
        let dateRange = app.buttons["Date Range"]
        let lastWeek = app.buttons["Last Week"]
        let dateApply = app.buttons["apply-date-filter"]
        let dateReset = app.buttons["reset-date-filter"]
        let from = app.descendants(matching: .any).matching(identifier: "date-range-from").firstMatch
        let through = app.descendants(matching: .any).matching(identifier: "date-range-through").firstMatch

        tap(editDate)
        XCTAssertFalse(dateReset.isEnabled)
        XCTAssertFalse(from.exists)
        XCTAssertFalse(through.exists)
        XCTAssertFalse(app.buttons["Any date"].exists)
        XCTAssertTrue(app.buttons["Last Month"].exists)
        XCTAssertTrue(app.buttons["Last Year"].exists)

        tap(lastWeek)
        XCTAssertTrue(lastWeek.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(from.exists)
        XCTAssertFalse(through.exists)
        assertLabel("Apply", on: dateApply)
        tap(dateApply)
        assertLabel("Show 2 sessions", on: apply)
        XCTAssertEqual(editDate.value as? String, "Last Week")

        tap(editDate)
        XCTAssertTrue(lastWeek.isSelected)
        tap(dateRange)
        XCTAssertTrue(dateRange.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(from.waitForExistence(timeout: 5))
        XCTAssertTrue(through.exists)
        tap(dateApply)
        assertLabel("Show 1 session", on: apply)
        tap(apply)
        assertLabel("1 of 6 sessions", on: resultCount)
        let appliedFilterValue = filters.value as? String

        tap(app.buttons["all-sessions-session-\(shared.id.uuidString)"])
        XCTAssertTrue(app.staticTexts["A shared victory"].waitForExistence(timeout: 8))
        tap(app.navigationBars[shared.game].buttons.firstMatch)
        assertLabel("1 of 6 sessions", on: resultCount)

        tap(filters)
        tap(editDate)
        XCTAssertTrue(dateRange.isSelected)
        tap(dateReset)
        XCTAssertTrue(from.waitForNonExistence(timeout: 5))
        XCTAssertFalse(through.exists)
        XCTAssertFalse(dateRange.isSelected)
        tap(app.navigationBars["Play date"].buttons.firstMatch)
        assertLabel("Show 1 session", on: apply)

        tap(editDate)
        tap(dateReset)
        tap(dateApply)
        assertLabel("Show 2 sessions", on: apply)

        tap(reset)
        assertLabel("Show 6 sessions", on: apply)
        XCTAssertFalse(reset.isEnabled)
        tap(app.navigationBars["Filter sessions"].buttons["Cancel"])
        assertLabel("1 of 6 sessions", on: resultCount)

        let playerChip = app.buttons["remove-filter-player"]
        assertLabel("Remove player filter, Ivy Moss", on: playerChip)
        tap(playerChip)
        assertLabel("2 of 6 sessions", on: resultCount)
        let afterRemovingChip = filters.value as? String

        tap(filters)
        tap(app.buttons["edit-filter-outcome"])
        tap(app.buttons["Losses"])
        assertLabel("Show 0 sessions", on: apply)
        tap(apply)
        assertLabel("0 of 6 sessions", on: resultCount)
        XCTAssertTrue(app.staticTexts["No matching sessions"].exists)
        XCTAssertTrue(app.buttons["remove-filter-game"].exists)
        XCTAssertTrue(clear.exists)

        tap(app.buttons["Edit filters"])
        tap(app.buttons["edit-filter-outcome"])
        tap(app.buttons["Any outcome"])
        assertLabel("Show 4 sessions", on: apply)
        tap(apply)
        assertLabel("4 of 6 sessions", on: resultCount)
        tap(clear)
        assertLabel("6 logged sessions", on: resultCount)
        XCTAssertFalse(clear.exists)
        XCTAssertEqual([initialFilterValue, appliedFilterValue, afterRemovingChip, filters.value as? String],
                       ["0 active filters", "4 active filters", "3 active filters", "0 active filters"])
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 12), "Could not tap \(element)", file: file, line: line)
        element.tap()
    }

    private func assertLabel(_ expected: String, on element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.wait(for: \.label, toEqual: expected, timeout: 10),
                      "Expected \(expected), got \(element.label)", file: file, line: line)
    }
}
