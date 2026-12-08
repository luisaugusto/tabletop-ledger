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

    func testShareSheetCancellationKeepsPhotoSelectionAndSavedJournal() throws {
        let session = makeSession(game: "Mosslight Routes", scores: ["72", "72", "65", " \t "],
                                  winners: [0, 1], photo: boardPhoto())
        let app = try launch(journalWith: session)
        openPreview(for: session, in: app)
        let image = app.images["recap-preview-image"]
        let includePhoto = app.switches["include-session-photo"]
        let share = app.buttons["share-recap-image"]
        let summary = "Mosslight Routes. Arden Pike. 72. Co-winner. Wren Bramble-Northwind Hollowell. 72. Co-winner. Sorrel Lane. 65. Mika Flint. No score."
        XCTAssertEqual(includePhoto.value as? String, "0")
        XCTAssertEqual(image.label, "\(summary) Session photo excluded")
        attachPreview(app, named: "forest-photo-off")

        includePhoto.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(includePhoto.value as? String, "1")
        XCTAssertEqual(image.label, "\(summary) Session photo included")
        attachPreview(app, named: "forest-photo-on")

        share.tap()
        let shareSheet = app.otherElements["ShareSheet.RemoteContainerView"].firstMatch
        XCTAssertTrue(shareSheet.waitForExistence(timeout: 12), "Expected the native iOS share sheet")
        let close = shareSheet.buttons["Close"].firstMatch
        if close.isHittable {
            close.tap()
        } else {
            let dismissRegion = app.otherElements["PopoverDismissRegion"].firstMatch
            XCTAssertTrue(dismissRegion.exists)
            dismissRegion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: 8))
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8), "Expected the preview after cancelling the share sheet")
        XCTAssertEqual(includePhoto.value as? String, "1")
        XCTAssertEqual(image.label, "\(summary) Session photo included")

        app.buttons["close-recap-preview"].tap()
        let openRecap = app.buttons["open-recap-preview"]
        XCTAssertTrue(openRecap.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.staticTexts[session.game].exists)
        openRecap.tap()
        XCTAssertTrue(includePhoto.waitForExistence(timeout: 8))
        XCTAssertEqual(includePhoto.value as? String, "0")
        XCTAssertEqual(image.label, "\(summary) Session photo excluded")
        app.buttons["close-recap-preview"].tap()

        // Relaunch using the same fixture and require the saved bytes to match.
        app.terminate()
        app.launchEnvironment["TABLETOP_LEDGER_VERIFY_JOURNAL"] = "1"
        app.launch()
        openSavedSession(session, in: app)
        XCTAssertTrue(app.buttons["open-recap-preview"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts[session.notes].exists)
    }

    func testNoPhotoOrRecordedWinner() throws {
        let session = makeSession(game: "The Moonlit Gardens of Brackenridge", scores: ["48", "48", "123456789", ""])
        let app = try launch(journalWith: session)
        openPreview(for: session, in: app)
        let summary = app.images["recap-preview-image"].label
        XCTAssertTrue(summary.contains(session.game))
        XCTAssertTrue(summary.contains("Arden Pike. 48. Wren Bramble-Northwind Hollowell. 48"))
        XCTAssertTrue(summary.contains("Sorrel Lane. 123456789"))
        XCTAssertTrue(summary.contains("Mika Flint. No score"))
        XCTAssertTrue(summary.contains("No winner recorded. Session photo excluded"))
        XCTAssertFalse(summary.contains("Co-winner"))
        XCTAssertFalse(app.switches["include-session-photo"].exists)
        attachPreview(app, named: "forest-no-photo-no-winner")
    }

    func testSingleWinnerAndUnreadablePhoto() throws {
        let session = makeSession(game: "Riverglass Rally", scores: ["1st", "2nd", "", ""],
                                  winners: [0], photo: Data([0x00]))
        let app = try launch(journalWith: session)
        openPreview(for: session, in: app)
        let summary = app.images["recap-preview-image"].label
        XCTAssertTrue(summary.contains("Arden Pike. 1st. Winner"))
        XCTAssertFalse(summary.contains("Co-winner"))
        XCTAssertFalse(summary.contains("No winner recorded"))
        XCTAssertTrue(summary.contains("Session photo excluded"))
        XCTAssertFalse(app.switches["include-session-photo"].exists)
    }

    private func makeSession(game: String, scores: [String], winners: Set<Int> = [], photo: Data? = nil) -> GameSession {
        let entries = zip(players, scores).enumerated().map { index, pair in
            Entry(playerID: pair.0.id, score: pair.1, isWinner: winners.contains(index))
        }
        return GameSession(game: game, date: Date(timeIntervalSince1970: 1_700_000_000), entries: entries,
                           rating: 4, notes: "Synthetic private rematch notes", photo: photo)
    }

    private func launch(journalWith session: GameSession) throws -> XCUIApplication {
        let app = XCUIApplication()
        let fixture = JournalData(players: players, sessions: [session])
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment = [
            "TABLETOP_LEDGER_TEST_JOURNAL": try JSONEncoder().encode(fixture).base64EncodedString(),
            "TABLETOP_LEDGER_TEST_JOURNAL_ID": UUID().uuidString
        ]
        app.launch()
        return app
    }

    private func openSavedSession(_ session: GameSession, in app: XCUIApplication) {
        let saved = app.descendants(matching: .any)
            .matching(identifier: "history-session-\(session.id.uuidString)").firstMatch
        XCTAssertTrue(saved.wait(for: \.isHittable, toEqual: true, timeout: 15), "Expected the saved session in History")
        saved.tap()
    }

    private func openPreview(for session: GameSession, in app: XCUIApplication) {
        openSavedSession(session, in: app)
        let openRecap = app.buttons["open-recap-preview"]
        XCTAssertTrue(openRecap.wait(for: \.isHittable, toEqual: true, timeout: 12), "Expected Share recap in session detail")
        XCTAssertTrue(app.buttons["Edit"].exists)
        openRecap.tap()
        XCTAssertTrue(app.images["recap-preview-image"].waitForExistence(timeout: 12), "Expected the rendered recap preview")
        let share = app.buttons["share-recap-image"]
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 12), "Expected Share image in the recap preview")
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
