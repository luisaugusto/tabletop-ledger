import UIKit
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

@MainActor
final class FirstSaveSyncTests: XCTestCase {
    private let game = "Pine Trails"
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    func testCancelLeavesSyncOffAndSessionSaved() {
        let app = launchAtSyncOffer()
        capture("offer")
        app.buttons["Enable iCloud Sync"].tap()
        let alert = app.alerts["Turn on iCloud Sync?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Not now"].exists)
        capture("confirmation")
        alert.buttons["Cancel"].tap()
        assertSavedDetail(in: app)
        assertSyncStatus(isPad ? "Stored on this iPad" : "Stored on this iPhone", in: app)
    }

    func testConfirmEnablesSync() {
        let app = launchAtSyncOffer()
        app.buttons["Enable iCloud Sync"].tap()
        let turnOn = app.alerts["Turn on iCloud Sync?"].buttons["Turn On"]
        XCTAssertTrue(turnOn.wait(for: \.isHittable, toEqual: true, timeout: 8))
        turnOn.tap()
        assertSavedDetail(in: app)
        assertSyncStatus("Up to date", in: app)
    }

    func testSignedOutExplainsRecoveryOnSavedDetail() {
        let app = launchAtSyncOffer(signedOut: true)
        app.buttons["Enable iCloud Sync"].tap()
        let problem = app.staticTexts["iCloud sign-in needed"]
        XCTAssertTrue(problem.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Not now"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Me → Settings → iCloud Sync")).firstMatch.exists)
        capture("unavailable")
        app.buttons["Done"].tap()
        XCTAssertTrue(problem.waitForNonExistence(timeout: 5))
        assertSavedDetail(in: app)
        assertSyncStatus("iCloud sign-in needed", in: app)
    }

    func testSwipeDismissalAndRelaunchKeepFirstSave() {
        let app = launchAtSyncOffer()
        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(grabber.wait(for: \.isHittable, toEqual: true, timeout: 5))
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.94)))
        assertSavedDetail(in: app)
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "TABLETOP_LEDGER_TEST_FIRST_SAVE")
        app.launch()
        if !isPad {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", game)).firstMatch
            XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 12))
            row.tap()
        }
        assertSavedDetail(in: app)
    }

    func testDeclineAtLargerText() {
        // Keep the full Log game → Save path, including reachability at larger text.
        let app = launch(textSize: .accessibilityMedium)
        logFirstSession(in: app)
        assertSyncOffer(in: app)
        capture("larger-text")
        app.buttons["Not now"].tap()
        assertSavedDetail(in: app)
    }

    private func launchAtSyncOffer(signedOut: Bool = false) -> XCUIApplication {
        let app = launch(firstSave: game, signedOut: signedOut)
        assertSyncOffer(in: app)
        return app
    }

    private func launch(firstSave: String? = nil, signedOut: Bool = false,
                        textSize: UIContentSizeCategory = .large) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", textSize.rawValue]
        app.launchEnvironment["TABLETOP_LEDGER_TEST_JOURNAL"] = UUID().uuidString
        app.launchEnvironment["TABLETOP_LEDGER_TEST_FIRST_SAVE"] = firstSave
        if signedOut { app.launchEnvironment["TABLETOP_LEDGER_TEST_ICLOUD"] = "signed-out" }
        app.launch()
        return app
    }

    private func logFirstSession(in app: XCUIApplication) {
        let log = app.buttons["Log game"]
        if isPad, !log.waitForExistence(timeout: 3) {
            let sidebar = app.buttons["Show Sidebar"]
            XCTAssertTrue(sidebar.wait(for: \.isHittable, toEqual: true, timeout: 8))
            sidebar.tap()
        }
        XCTAssertTrue(log.wait(for: \.isHittable, toEqual: true, timeout: 15))
        log.tap()
        let title = app.textFields["Game name"]
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 8))
        title.tap()
        title.typeText(game + "\n")
        app.tapSaveSession()
    }

    private func assertSyncOffer(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Enable iCloud Sync"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(app.staticTexts[isPad ? "Saved on this iPad only" : "Saved on this iPhone only"].exists)
        let decline = app.buttons["Not now"]
        XCTAssertTrue(decline.isHittable)
        XCTAssertGreaterThanOrEqual(decline.frame.height, 44)
        XCTAssertFalse(app.scrollViews["session-editor-scroll"].exists)
    }

    private func assertSavedDetail(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Not now"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars[game].waitForExistence(timeout: 8))
        let scores = app.scrollViews["session-detail-scroll"].staticTexts["Players & scores"]
        XCTAssertTrue(scores.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    private func assertSyncStatus(_ status: String, in app: XCUIApplication) {
        let me = isPad ? app.buttons["Me"].firstMatch : app.tabBars.buttons["Me"]
        me.tap()
        let gear = app.buttons["profile-settings"]
        XCTAssertTrue(gear.wait(for: \.isHittable, toEqual: true, timeout: 8))
        gear.tap()
        let link = app.buttons["icloud-sync-link"]
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        XCTAssertEqual(link.value as? String, status)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "first-save-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
