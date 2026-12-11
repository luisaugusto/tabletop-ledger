import Contacts
import ContactsUI
import CoreTransferable
import ImageIO
import XCTest
import SwiftUI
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

    #if DEBUG && targetEnvironment(simulator)
    func testPostHogRequestsContainOnlyAllowedEventsAndProperties() throws {
        var requests: [URLRequest] = []
        let analytics = ProductAnalytics.postHog(projectToken: "phc_synthetic_test") { requests.append($0) }
        analytics.capture(.sessionCreated(source: .manual))
        analytics.capture(.playAgainUsed)
        analytics.capture(.sessionCreated(source: .playAgain))

        let expected: [(event: String, source: String?)] = [
            ("session_created", "manual"), ("play_again_used", nil), ("session_created", "play_again")
        ]
        XCTAssertEqual(requests.count, expected.count)
        var distinctIDs: Set<UUID> = []
        for (request, event) in zip(requests, expected) {
            XCTAssertEqual(request.url?.absoluteString, "https://us.i.posthog.com/i/v0/e/")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "TabletopLedger")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "*")

            let json = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
            let payload = try XCTUnwrap(json as? [String: Any])
            XCTAssertEqual(Set(payload.keys), ["api_key", "event", "properties"])
            XCTAssertEqual(payload["api_key"] as? String, "phc_synthetic_test")
            XCTAssertEqual(payload["event"] as? String, event.event)
            let properties = try XCTUnwrap(payload["properties"] as? [String: Any])
            var keys: Set<String> = ["distinct_id", "$process_person_profile", "$geoip_disable"]
            if event.source != nil { keys.insert("source") }
            XCTAssertEqual(Set(properties.keys), keys)
            XCTAssertEqual(properties["source"] as? String, event.source)
            XCTAssertEqual(properties["$process_person_profile"] as? Bool, false)
            XCTAssertEqual(properties["$geoip_disable"] as? Bool, true)
            let id = try XCTUnwrap(properties["distinct_id"] as? String)
            distinctIDs.insert(try XCTUnwrap(UUID(uuidString: id)))
        }
        XCTAssertEqual(distinctIDs.count, expected.count)
    }
    #endif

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
        let profile = try render(ProfileView(onShowPlayers: {}).environment(store))
        try store.renameMe("Synthetic renamed player")
        XCTAssertNotEqual(profile, try render(ProfileView(onShowPlayers: {}).environment(store)))
    }

    func testProfileSessionCountUpdatesWhenRecordsAreAddedAndRemoved() throws {
        let store = JournalStore(url: try scratch().appendingPathComponent("synthetic.json"))
        let opponent = Player(name: "Synthetic opponent")
        let first = GameSession(game: "Synthetic rematch", entries: [Entry(playerID: opponent.id)])
        let second = GameSession(game: first.game, entries: [Entry(playerID: opponent.id)])

        // Both records are for the same game and only include the opponent.
        func countLabel() -> String? {
            SessionHistoryHeading(totalCount: store.data.sessions.count).accessibilityCountLabel
        }
        XCTAssertNil(SessionHistoryHeading(totalCount: nil).accessibilityCountLabel)
        XCTAssertEqual(countLabel(), "0 logged sessions")

        try withHostedWindow(ProfileView(onShowPlayers: {}).environment(store)) { window in
            let empty = try snapshot(window)
            try store.save(first, players: [opponent])
            XCTAssertEqual(countLabel(), "1 logged session")
            let single = try snapshot(window)
            XCTAssertNotEqual(empty, single, "Saving the first record updates the heading.")

            try store.save(second, players: [])
            XCTAssertEqual(countLabel(), "2 logged sessions")
            XCTAssertEqual(PlayerStats.calculate(store.me.id, sessions: store.data.sessions).played, 0)
            let multiple = try snapshot(window)
            XCTAssertNotEqual(single, multiple, "A repeat session updates the heading.")
            XCTAssertNotEqual(empty, multiple)

            store.data.sessions.removeAll { $0.id == second.id }
            XCTAssertEqual(countLabel(), "1 logged session")
            let afterRemoval = try snapshot(window)
            XCTAssertNotEqual(multiple, afterRemoval, "Removing a record updates the heading.")
            store.data.sessions.removeAll { $0.id == first.id }
            XCTAssertEqual(countLabel(), "0 logged sessions")
            XCTAssertNotEqual(afterRemoval, try snapshot(window), "Removing the last record updates the heading.")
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
