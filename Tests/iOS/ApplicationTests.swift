import Contacts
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

    func testHistoryAndPlayersReflectSavedRecords() throws {
        let store = JournalStore(url: try scratch().appendingPathComponent("empty.json"))
        let history = HistoryView(path: .constant([]), openMe: {}).environment(store)
        let emptyHistory = try render(history)
        let emptyPlayers = try render(PlayersView().environment(store))
        let alex = Player(name: "Synthetic Alex")
        try store.save(GameSession(game: "Synthetic game", entries: [Entry(playerID: store.me.id),
                       Entry(playerID: alex.id, isWinner: true)], rating: 3), players: [alex])
        XCTAssertNotEqual(emptyHistory, try render(history))
        XCTAssertNotEqual(emptyPlayers, try render(PlayersView().environment(store)))
    }

    func testProfileStatsCardKeepsItsHeightAtNarrowWidth() {
        let me = Player(name: "Synthetic Me", isMe: true)
        let card = StatsCard(player: me, sessions: [], linksToGames: true, onShowPlayers: {})
            .environment(\.dynamicTypeSize, .large)
        let host = UIHostingController(rootView: card)

        let wide = host.sizeThatFits(in: CGSize(width: 390, height: 500))
        let narrow = host.sizeThatFits(in: CGSize(width: 318, height: 500))

        XCTAssertEqual(narrow.height, wide.height, accuracy: 1)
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

    #if DEBUG && targetEnvironment(simulator)
    func testAnalyticsChecksConsentOnEveryEvent() {
        var allowed = false
        var requests: [URLRequest] = []
        let analytics = ProductAnalytics.postHog(projectToken: "phc_synthetic_test") { requests.append($0) }
            .gated { allowed }
        analytics.capture(.playAgainUsed)
        XCTAssertTrue(requests.isEmpty)
        allowed = true
        analytics.capture(.sessionCreated(source: .manual, scoreMode: .single))
        XCTAssertEqual(requests.count, 1)
        allowed = false
        analytics.capture(.playAgainUsed)
        analytics.capture(.sessionCreated(source: .playAgain, scoreMode: .breakdown))
        XCTAssertEqual(requests.count, 1)
    }

    func testPostHogRequestsContainOnlyAllowedEventsAndProperties() throws {
        var requests: [URLRequest] = []
        let analytics = ProductAnalytics.postHog(projectToken: "phc_synthetic_test") { requests.append($0) }
        analytics.capture(.sessionCreated(source: .manual, scoreMode: .single))
        analytics.capture(.playAgainUsed)
        analytics.capture(.sessionCreated(source: .playAgain, scoreMode: .breakdown))

        let expected: [(event: String, source: String?, scoreMode: String?)] = [
            ("session_created", "manual", "single"),
            ("play_again_used", nil, nil),
            ("session_created", "play_again", "breakdown")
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
            if event.scoreMode != nil { keys.insert("score_mode") }
            XCTAssertEqual(Set(properties.keys), keys)
            XCTAssertEqual(properties["source"] as? String, event.source)
            XCTAssertEqual(properties["score_mode"] as? String, event.scoreMode)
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
        XCTAssertNil(editedRecap.photo)
        let editedPreview = RecapRendering(recap: editedRecap, includePhoto: false)
        XCTAssertEqual(try XCTUnwrap(editedPreview.output).item.data, plain.item.data)
        edited.photo = Data([0x00])
        let unreadable = SessionRecap(session: edited, store: store)
        XCTAssertNil(unreadable.photo)
        let unreadablePreview = RecapRendering(recap: unreadable, includePhoto: true)
        XCTAssertFalse(unreadablePreview.includesPhoto)
        XCTAssertEqual(try XCTUnwrap(unreadablePreview.output).item.data, plain.item.data)
    }

    func testRecapShowsBreakdownTotalsAndBlankScores() throws {
        let (store, _, session) = try fixture()
        let buildings = ScoreCategory(name: "Buildings")
        let penalties = ScoreCategory(name: "Penalties")
        var breakdown = session
        breakdown.scoreFormat = .breakdown
        breakdown.scoreCategories = [buildings, penalties]
        breakdown.entries[0].subtotals = [buildings.id: "36", penalties.id: "-4"]

        let recap = SessionRecap(session: breakdown, store: store)
        XCTAssertEqual(recap.rows.map(\.score), [Decimal(32).formatted(), nil, nil])
        XCTAssertEqual(recap.rows.map(\.isWinner), [true, true, false])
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

    func testPlayerContactsSaveOnlyTheSelectedPersonalName() throws {
        let contact = CNMutableContact()
        contact.givenName = " \nLark  "
        contact.organizationName = "Synthetic Organization"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0101"))]
        contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "lark@example.invalid")]

        let name = try XCTUnwrap(PlayerContacts.name(from: contact))
        XCTAssertEqual(name, PlayerSearch.Contact(id: contact.identifier, name: "Lark"))
        let url = try scratch().appendingPathComponent("contact-player.json")
        let store = JournalStore(url: url)
        var search = PlayerSearch()
        let match = try XCTUnwrap(search.matches(query: "lark", players: store.data.players,
                                                 journalPlayers: store.data.players, inGame: [], contacts: [name]).first)
        let player = search.player(for: match, in: store.data.players)
        XCTAssertNotEqual(player.id.uuidString, name.id)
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

    func testPlayerContactsRequireAUsablePersonalName() {
        let contact = CNMutableContact()
        contact.givenName = " \n "
        contact.namePrefix = "Dr."
        contact.organizationName = "Synthetic Organization"
        contact.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: "555-0102"))]
        contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: "unnamed@example.invalid")]

        XCTAssertNil(PlayerContacts.name(from: contact))
        contact.givenName = "unnamed@example.invalid"
        contact.familyName = "555-0102"
        XCTAssertNil(PlayerContacts.name(from: contact))
        contact.nickname = " Wren "
        XCTAssertEqual(PlayerContacts.name(from: contact)?.name, "Wren")
    }

    func testPlayerContactsAllowFullAndLimitedAccess() {
        XCTAssertFalse(PlayerContacts.canReadNames(.notDetermined))
        XCTAssertFalse(PlayerContacts.canReadNames(.denied))
        XCTAssertFalse(PlayerContacts.canReadNames(.restricted))
        XCTAssertTrue(PlayerContacts.canReadNames(.authorized))
        if #available(iOS 18.0, *) {
            XCTAssertTrue(PlayerContacts.canReadNames(.limited))
        }
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription"))
    }
}
