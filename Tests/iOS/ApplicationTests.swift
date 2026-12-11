import Contacts
import ContactsUI
import CoreTransferable
import ImageIO
import XCTest
import SwiftUI
import CloudKit
import UniformTypeIdentifiers
@testable import GameJournal

/// Hosted in the app on a newly created, disposable Simulator. All stores use
/// explicit synthetic URLs; these tests never open the default journal URL.
@MainActor
final class ApplicationTests: XCTestCase {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func fixture(journalURL: URL? = nil) throws -> (JournalStore, Player, GameSession) {
        let url = try journalURL ?? scratch().appendingPathComponent("synthetic.json")
        let store = JournalStore(url: url)
        let alex = Player(name: "Synthetic Alex")
        let bea = Player(name: "Synthetic Bea")
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }.pngData()
        let session = GameSession(game: "Synthetic tie", date: Date(timeIntervalSince1970: 1_700_000_000),
                                  entries: [Entry(playerID: store.me.id, score: "42", isWinner: true),
                                            Entry(playerID: alex.id, score: "42", isWinner: true),
                                            Entry(playerID: bea.id)],
                                  rating: 4, notes: "Synthetic rematch notes", photo: photo)
        try store.save(session, players: [alex, bea])
        try store.save(GameSession(game: "Synthetic loss", entries: [Entry(playerID: store.me.id),
                       Entry(playerID: alex.id, isWinner: true)]), players: [])
        try store.save(GameSession(game: "Synthetic undecided", entries: [Entry(playerID: store.me.id),
                       Entry(playerID: alex.id)]), players: [])
        return (store, alex, session)
    }

    private func withHostedWindow<V: View, Result>(
        _ view: V, perform: (UIWindow) throws -> Result
    ) throws -> Result {
        let host = UIHostingController(rootView: view.preferredColorScheme(.light))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 430, height: 1800)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        host.view.frame = window.bounds
        return try perform(window)
    }

    /// Render the actual SwiftUI hierarchy, including Canvas and lazy children.
    private func snapshot(_ window: UIWindow, settle: TimeInterval = 0.25) throws -> Data {
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        XCTAssertEqual(image.size, window.bounds.size)
        return try XCTUnwrap(image.pngData())
    }

    private func render<V: View>(_ view: V, settle: TimeInterval = 0.25) throws -> Data {
        try withHostedWindow(view) { window in
            try snapshot(window, settle: settle)
        }
    }

    func testStatisticsAndPersistence() throws {
        let (store, alex, session) = try fixture()
        let stats = PlayerStats.calculate(store.me.id, sessions: store.data.sessions)
        XCTAssertEqual(stats.played, 3)
        XCTAssertEqual(stats.wins, 1)
        XCTAssertEqual(stats.decided, 2)
        XCTAssertEqual(stats.rate, "50%")
        XCTAssertEqual(PlayerStats.calculate(alex.id, sessions: store.data.sessions).rate, "100%")
        XCTAssertEqual(PlayerStats.calculate(UUID(), sessions: store.data.sessions).rate, "—")
        XCTAssertEqual(store.name(alex.id), "Synthetic Alex")
        XCTAssertEqual(store.name(UUID()), "Unknown player")
        try store.renameMe("Synthetic Me")
        XCTAssertEqual(store.me.name, "Synthetic Me")
        var edited = session
        edited.photo = nil
        edited.notes = "Edited synthetic notes"
        try store.save(edited, players: [alex, alex])
        XCTAssertEqual(store.data.sessions.count, 3)
        XCTAssertEqual(store.data.players.count, 3)
        XCTAssertNil(store.data.sessions[0].photo)
        let url = try scratch().appendingPathComponent("roundtrip.json")
        try JSONEncoder().encode(store.data).write(to: url, options: .atomic)
        let reopened = JournalStore(url: url)
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.data.players, store.data.players)
        XCTAssertEqual(reopened.data.sessions, store.data.sessions)
    }

    func testSyncMigratesAndRetriesWithoutDuplicates() async throws {
        try await SyncStorageScenarios.migrationAndRetry(in: scratch())
    }

    func testSyncConvergesOnEditsAndDeletions() async throws {
        try await SyncStorageScenarios.conflictsAndDeletions(in: scratch())
    }

    func testSyncKeepsAccountsIsolated() async throws {
        try await SyncStorageScenarios.accountIsolation(in: scratch())
    }

    func testCloudRecordAssetAndTombstoneEncoding() throws {
        let photo = Data(repeating: 0xF2, count: 1_100_000)
        let session = GameSession(game: "Synthetic CloudKit asset", notes: "Synthetic notes", photo: photo)
        let key = JournalRecordKey.session(session.id)
        let record = CKRecord(recordType: "LedgerRecord", recordID: CKRecord.ID(recordName: key.name))
        let change = JournalChange(key: key, version: .next(after: nil), value: .session(session))
        XCTAssertThrowsError(try CloudKitJournal.version(of: record))
        let staging = try scratch().appendingPathComponent("asset.json")
        try CloudKitJournal.encode(change, in: record, staging: staging)
        XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), change)
        let deleted = JournalChange(key: key, version: .next(after: change.version, deleted: true), value: nil)
        try CloudKitJournal.encode(deleted, in: record, staging: staging)
        XCTAssertNil(record["contents"])
        XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), deleted)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.networkUnavailable)), .offline)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.notAuthenticated)), .signedOut)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.serverRecordChanged)), .conflict)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.quotaExceeded)), .unavailable)
    }

    func testSyncSettingsRendersPausedStatesAtAccessibilitySize() async throws {
        let (store, _, _) = try fixture()
        let cloud = SyntheticJournalCloud()
        let sync = JournalSync(store: store, cloud: cloud)
        func page() throws -> Data {
            try render(NavigationStack { SyncSettingsView(sync: sync) }.dynamicTypeSize(.accessibility5))
        }
        let off = try page()
        cloud.account = nil
        await sync.refresh(checkAccount: true)
        XCTAssertEqual(sync.status, .signedOut)
        let signedOut = try page()
        XCTAssertNotEqual(off, signedOut)
        cloud.account = "synthetic-account-a"
        await sync.accountChanged()
        try await sync.turnOn(expectedAccount: cloud.account)
        let syncing = try page()
        XCTAssertNotEqual(off, syncing)
        cloud.accountError = .offline
        await sync.refresh()
        XCTAssertEqual(sync.status, .offline)
        XCTAssertNotEqual(syncing, try page())
        cloud.accountError = nil
        cloud.account = "synthetic-account-b"
        await sync.accountChanged()
        XCTAssertEqual(sync.status, .accountChanged)
        XCTAssertNotEqual(signedOut, try page())
    }

    func testCorruptJournalAndFailedWriteArePreserved() throws {
        let root = try scratch()
        let url = root.appendingPathComponent("corrupt.json")
        let bytes = Data("invalid synthetic JSON".utf8)
        try bytes.write(to: url)
        let corrupt = JournalStore(url: url)
        XCTAssertNotNil(corrupt.error)
        XCTAssertThrowsError(try corrupt.renameMe("Do not save"))
        XCTAssertThrowsError(try corrupt.save(GameSession(game: "Blocked"), players: []))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let failed = JournalStore(url: root.appendingPathComponent("missing/journal.json"))
        let original = failed.me
        XCTAssertThrowsError(try failed.renameMe("Do not save"))
        XCTAssertEqual(failed.me, original)
        XCTAssertTrue(failed.data.sessions.isEmpty)
    }

    func testHistoryAndPlayersReflectSavedRecords() throws {
        let store = JournalStore(url: try scratch().appendingPathComponent("empty.json"))
        let emptyHistory = try render(HistoryView(path: .constant([])).environment(store))
        let emptyPlayers = try render(PlayersView().environment(store))
        let alex = Player(name: "Synthetic Alex")
        try store.save(GameSession(game: "Synthetic game", entries: [Entry(playerID: store.me.id),
                       Entry(playerID: alex.id, isWinner: true)], rating: 3), players: [alex])
        XCTAssertNotEqual(emptyHistory, try render(HistoryView(path: .constant([])).environment(store)))
        XCTAssertNotEqual(emptyPlayers, try render(PlayersView().environment(store)))
    }

    func testAllSessionsRendersEmptyJournalAndUpdatesTotalWithActiveFilter() throws {
        let store = JournalStore(url: try scratch().appendingPathComponent("synthetic.json"))
        let empty = try render(NavigationStack { AllSessionsView() }.environment(store))
        let guest = Player(name: "Synthetic guest")
        let first = GameSession(game: "Synthetic first game", entries: [Entry(playerID: guest.id)])
        try store.save(first, players: [guest])
        XCTAssertNotEqual(empty, try render(NavigationStack { AllSessionsView() }.environment(store)))

        try withHostedWindow(NavigationStack {
            AllSessionsView(initialFilter: .gameTitle(first.game))
        }.environment(store)) { window in
            let single = try snapshot(window)
            let unrelated = GameSession(game: "Synthetic other game", entries: [Entry(playerID: guest.id)])
            try store.save(unrelated, players: [])
            XCTAssertNotEqual(single, try snapshot(window), "Adding a record outside the filter updates the total.")
        }
    }

    func testSessionDetailsAndEditorRenderRecordedAndEmptyFields() throws {
        let (store, _, session) = try fixture()
        let detail = try render(NavigationStack { SessionDetail(sessionID: session.id) }.environment(store))
        let missing = try render(NavigationStack { SessionDetail(sessionID: UUID()) }.environment(store))
        XCTAssertNotEqual(detail, missing)
        let recorded = try render(NavigationStack {
            SessionEditor(session: session, players: store.data.players)
        }.environment(store))
        let blank = GameSession(entries: [Entry(playerID: store.me.id)])
        let newEditor = try render(NavigationStack {
            SessionEditor(session: blank, players: store.data.players)
        }.environment(store))
        XCTAssertNotEqual(recorded, newEditor)
        var unrecorded = session
        unrecorded.photo = nil
        unrecorded.notes = ""
        unrecorded.rating = 0
        unrecorded.entries = unrecorded.entries.map { var entry = $0; entry.isWinner = false; return entry }
        try store.save(unrecorded, players: [])
        XCTAssertNotEqual(detail, try render(NavigationStack {
            SessionDetail(sessionID: session.id)
        }.environment(store)))
    }

    func testPlayAgainDraftPrefillsGameAndPlayersAndResetsResults() throws {
        let (_, _, source) = try fixture()
        let calendar = Calendar.current
        let before = Date()
        let draft = source.playAgainDraft()
        let after = Date()

        XCTAssertEqual(draft.game, source.game)
        XCTAssertEqual(draft.entries.map(\.playerID), source.entries.map(\.playerID))
        XCTAssertTrue(calendar.isDate(draft.date, inSameDayAs: before) ||
                      calendar.isDate(draft.date, inSameDayAs: after))
        XCTAssertTrue(draft.entries.allSatisfy { $0.score.isEmpty && !$0.isWinner })
        XCTAssertEqual(draft.rating, 0)
        XCTAssertEqual(draft.notes, "")
        XCTAssertNil(draft.photo)

        let nextDraft = source.playAgainDraft()
        XCTAssertEqual(Set([source.id, draft.id, nextDraft.id]).count, 3)
        let allEntryIDs = (source.entries + draft.entries + nextDraft.entries).map(\.id)
        XCTAssertEqual(Set(allEntryIDs).count, allEntryIDs.count)
    }

    func testPlayAgainDraftDoesNotWriteUntilSavedAndSavePreservesSource() throws {
        let url = try scratch().appendingPathComponent("replay.json")
        let (store, _, source) = try fixture(journalURL: url)
        let originalSessions = store.data.sessions
        let originalBytes = try Data(contentsOf: url)

        let discarded = source.playAgainDraft()
        XCTAssertEqual(store.data.sessions, originalSessions)
        XCTAssertEqual(try Data(contentsOf: url), originalBytes)

        var saved = source.playAgainDraft()
        XCTAssertNotEqual(saved.id, discarded.id)
        saved.entries[0].score = "81"
        saved.notes = "New session notes"
        try store.save(saved, players: store.data.players)

        XCTAssertEqual(store.data.sessions, originalSessions + [saved])
        XCTAssertEqual(JournalStore(url: url).data.sessions, originalSessions + [saved])
    }

    func testRecapExportsThePreviewAsPNG() async throws {
        let (store, _, session) = try fixture()
        let recap = SessionRecap(session: session, store: store)
        let withoutPhoto = RecapRendering(recap: recap, includePhoto: false)
        let withPhoto = RecapRendering(recap: recap, includePhoto: true)
        let plain = try XCTUnwrap(withoutPhoto.output)
        let illustrated = try XCTUnwrap(withPhoto.output)
        let png = illustrated.item.data
        if #available(iOS 18.2, *) {
            let exported = try await illustrated.item.exported(as: .png)
            XCTAssertEqual(exported, png)
        }
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let plainImage = try XCTUnwrap(plain.image.cgImage)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        XCTAssertEqual(image.width, 1_200)
        XCTAssertEqual(image.height, try XCTUnwrap(illustrated.image.cgImage).height)
        XCTAssertEqual(image.height, plainImage.height + 133 * 3)
        XCTAssertFalse(withoutPhoto.includesPhoto)
        XCTAssertTrue(withPhoto.includesPhoto)

        var edited = session
        edited.id = UUID()
        edited.date = .distantFuture
        edited.notes = "Different synthetic notes"
        edited.rating = 1
        edited.photo = nil
        let editedRecap = SessionRecap(session: edited, store: store)
        let editedPreview = RecapRendering(recap: editedRecap, includePhoto: false)
        XCTAssertEqual(try XCTUnwrap(editedPreview.output).item.data, plain.item.data)
    }

    func testPlayerProfileAndHeadToHeadReflectOutcomes() throws {
        let (store, alex, _) = try fixture()
        let before = try render(NavigationStack { PlayerDetail(player: alex) }.environment(store))
        try store.save(GameSession(game: "Synthetic win", entries: [Entry(playerID: store.me.id, isWinner: true),
                       Entry(playerID: alex.id)]), players: [])
        XCTAssertNotEqual(before, try render(NavigationStack { PlayerDetail(player: alex) }.environment(store)))
        let profile = try render(ProfileView().environment(store))
        try store.renameMe("Synthetic renamed player")
        XCTAssertNotEqual(profile, try render(ProfileView().environment(store)))
    }

    func testProfileSessionCountUpdatesWhenRecordsAreAddedAndRemoved() throws {
        let store = JournalStore(url: try scratch().appendingPathComponent("synthetic.json"))
        let opponent = Player(name: "Synthetic opponent")
        let first = GameSession(game: "Synthetic rematch", entries: [Entry(playerID: opponent.id)])
        let second = GameSession(game: first.game, entries: [Entry(playerID: opponent.id)])

        // These records leave the profile's personal stats and rows unchanged.
        try withHostedWindow(ProfileView().environment(store)) { window in
            let empty = try snapshot(window)
            try store.save(first, players: [opponent])
            let single = try snapshot(window)
            XCTAssertNotEqual(empty, single, "Saving the first record updates the heading.")
            try store.save(second, players: [])
            let multiple = try snapshot(window)
            XCTAssertNotEqual(single, multiple, "A repeat session updates the heading.")
            XCTAssertNotEqual(empty, multiple)

            try store.deleteSession(second.id)
            XCTAssertEqual(single, try snapshot(window), "Removing a record restores the prior count.")
            try store.deleteSession(first.id)
            XCTAssertNotEqual(single, try snapshot(window), "Removing the last record updates the heading.")
        }
    }

    func testArtworkRatingsPhotosAndLaunch() throws {
        let (_, _, session) = try fixture()
        XCTAssertNotEqual(try render(Stars(rating: 0)), try render(Stars(rating: 5)))
        XCTAssertNotEqual(try render(PhotoTile(data: nil)), try render(PhotoTile(data: session.photo)))
        XCTAssertEqual(try render(PhotoTile(data: nil)), try render(PhotoTile(data: Data([0x00]))))
        XCTAssertNotEqual(try render(ForestHeader(stretch: 0)), try render(ForestHeader(stretch: 160)))
        let initial = try render(LaunchExperience { Text("Synthetic launch complete") }, settle: 0.01)
        let finished = try render(LaunchExperience { Text("Synthetic launch complete") }, settle: 1.5)
        XCTAssertNotEqual(initial, finished)
    }

    func testCameraCoordinatorDeliversCancellationAndSyntheticImage() {
        var delivered: [UIImage?] = []
        let picker = CameraPicker { delivered.append($0) }
        let coordinator = picker.makeCoordinator()
        // No camera permission or capture is requested.
        let controller = UIImagePickerController()
        coordinator.imagePickerControllerDidCancel(controller)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        coordinator.imagePickerController(controller, didFinishPickingMediaWithInfo: [.originalImage: image])
        XCTAssertEqual(delivered.count, 2)
        XCTAssertNil(delivered[0])
        XCTAssertTrue(delivered[1] === image)
    }

    func testContactPickerDeliversOnlyTheSelectedPersonalName() throws {
        var delivered: [ContactPicker.Outcome] = []
        let picker = ContactPicker { delivered.append($0) }
        let coordinator = picker.makeCoordinator()
        let controller = CNContactPickerViewController()
        let contact = CNMutableContact()
        contact.givenName = " \nLark  "
        contact.organizationName = "Synthetic Organization"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0101"))]
        contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "lark@example.invalid")]

        coordinator.contactPicker(controller, didSelect: contact)
        XCTAssertEqual(delivered, [.selectedName("Lark")])

        let url = try scratch().appendingPathComponent("contact-player.json")
        let store = JournalStore(url: url)
        guard case .selectedName(let name) = delivered.first else { return XCTFail("Expected a personal name") }
        let player = Player(name: name)
        let session = GameSession(game: "Synthetic journal", entries: [Entry(playerID: player.id)])
        try store.save(session, players: [player])

        let reopened = JournalStore(url: url)
        XCTAssertEqual(reopened.data.players.last, player)
        XCTAssertEqual(reopened.data.sessions.first?.entries.first?.playerID, player.id)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let savedRoster = try XCTUnwrap(json["players"] as? [[String: Any]])
        let record = try XCTUnwrap(savedRoster.last)
        XCTAssertEqual(Set(record.keys), ["id", "name", "isMe"])
        XCTAssertEqual(record["name"] as? String, "Lark")
        XCTAssertEqual(record["id"] as? String, player.id.uuidString)
    }

    func testContactPickerReportsNamesAbsentFromContactAndCancellation() {
        var delivered: [ContactPicker.Outcome] = []
        let coordinator = ContactPicker { delivered.append($0) }.makeCoordinator()
        let controller = CNContactPickerViewController()
        let contact = CNMutableContact()
        contact.givenName = " \n "
        contact.namePrefix = "Dr."
        contact.organizationName = "Synthetic Organization"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0102"))]
        contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "unnamed@example.invalid")]

        coordinator.contactPicker(controller, didSelect: contact)
        contact.givenName = "unnamed@example.invalid"
        contact.familyName = "555-0102"
        coordinator.contactPicker(controller, didSelect: contact)
        contact.nickname = " Wren "
        coordinator.contactPicker(controller, didSelect: contact)
        coordinator.contactPickerDidCancel(controller)

        XCTAssertEqual(delivered, [.missingName, .missingName, .selectedName("Wren"), .cancelled])
    }
}
