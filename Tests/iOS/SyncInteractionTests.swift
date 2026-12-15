import XCTest

final class SyncInteractionTests: XCTestCase {
    @MainActor func testMeSettingsConfirmAndCancelBothActions() {
        let app = XCUIApplication()
        app.launchEnvironment["LEDGER_UI_TEST_RUN"] = UUID().uuidString
        app.launch()

        let me = app.tabBars.buttons["Me"]
        XCTAssertTrue(me.waitForExistence(timeout: 10))
        me.tap()
        let gear = app.buttons["profile-settings"]
        XCTAssertTrue(gear.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let link = app.buttons["icloud-sync-link"]
        XCTAssertFalse(link.exists)
        gear.tap()
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        XCTAssertTrue(link.isHittable)
        XCTAssertEqual(link.value as? String, "Stored on this iPhone")
        link.tap()

        XCTAssertTrue(app.navigationBars["iCloud Sync"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["What syncs"].exists)
        XCTAssertTrue(app.staticTexts["Stored on this iPhone"].exists)
        let on = app.buttons["Turn On iCloud Sync"]
        XCTAssertTrue(on.isHittable)
        on.tap()
        let enable = app.alerts["Turn on iCloud Sync?"]
        XCTAssertTrue(enable.waitForExistence(timeout: 5))
        enable.buttons["Cancel"].tap()
        XCTAssertTrue(on.isEnabled)
        on.tap()
        enable.buttons["Turn On"].tap()

        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 5))
        app.navigationBars["iCloud Sync"].buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(link.value as? String, "Up to date")
        link.tap()

        let off = app.buttons["Turn Off iCloud Sync"]
        XCTAssertTrue(off.wait(for: \.isHittable, toEqual: true, timeout: 5))
        off.tap()
        let disable = app.alerts["Turn off iCloud Sync?"]
        XCTAssertTrue(disable.waitForExistence(timeout: 5))
        disable.buttons["Cancel"].tap()
        XCTAssertTrue(off.isEnabled)
        off.tap()
        disable.buttons["Turn Off"].tap()
        XCTAssertTrue(app.staticTexts["Stored on this iPhone"].waitForExistence(timeout: 5))

        app.navigationBars["iCloud Sync"].buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        XCTAssertEqual(link.value as? String, "Stored on this iPhone")
        settings.buttons.firstMatch.tap()
        XCTAssertTrue(gear.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
}
