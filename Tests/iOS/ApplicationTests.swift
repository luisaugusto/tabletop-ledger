import Contacts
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
    func testCatalogRouteAndSimulatorProof() async {
        #if LEDGER_ATTESTED_CATALOG
        XCTAssertTrue(BGDBClient.live(consent: nil).usesBackend)
        #else
        XCTAssertFalse(BGDBClient.live(consent: nil).usesBackend)
        #endif

        #if LEDGER_ATTESTED_CATALOG && DEBUG && targetEnvironment(simulator) && LEDGER_LOCAL_CATALOG_DEBUG
        // Do not initialize the SDK or request a real debug token in tests.
        XCTAssertEqual(CatalogAppCheck.configuration?.provider, .simulatorDebug)
        #elseif targetEnvironment(simulator)
        guard CatalogAppCheck.configuration == nil else {
            return XCTFail("Unexpected provider in a Simulator build without local opt-in")
        }
        var failures: [CatalogFailure] = []
        let catalog = BGDBClient(route: .backend(token: CatalogAppCheck.token), report: { failures.append($0) }) { _ in
            XCTFail("A Simulator without local opt-in must not send a request")
            throw URLError(.cancelled)
        }
        let results = await catalog.suggestions(for: "Synthetic title")
        XCTAssertEqual(results, .unavailable)
        XCTAssertEqual(failures, [.init(.unavailable)])
        #endif
    }

    func testCatalogRegistrations() throws {
        let preview = "app.luis.GameJournal.preview"
        let production = "app.luis.GameJournal"
        let pins = ["ProjectID": "synthetic-ledger", "ProjectNumber": "123",
                    "PreviewAppID": "1:123:ios:aa", "ProductionAppID": "1:123:ios:bb"]
        let previewPlist = ["PROJECT_ID": "synthetic-ledger", "GCM_SENDER_ID": "123",
                            "BUNDLE_ID": preview, "GOOGLE_APP_ID": "1:123:ios:aa", "API_KEY": "synthetic"]
        var productionPlist = previewPlist
        productionPlist["BUNDLE_ID"] = production
        productionPlist["GOOGLE_APP_ID"] = "1:123:ios:bb"

        func accepts(_ provider: CatalogAppCheck.Provider, _ bundleID: String?, _ registration: [String: Any],
                     settings: [String: String]? = nil) throws -> Bool {
            let data = try PropertyListSerialization.data(fromPropertyList: registration, format: .xml, options: 0)
            guard let options = CatalogAppCheck.options(for: provider, bundleID: bundleID,
                                                        pins: settings ?? pins, plist: data) else { return false }
            XCTAssertEqual(options.bundleID, bundleID)
            XCTAssertEqual(options.googleAppID, registration["GOOGLE_APP_ID"] as? String)
            XCTAssertEqual(options.projectID, pins["ProjectID"])
            XCTAssertEqual(options.gcmSenderID, pins["ProjectNumber"])
            return true
        }

        XCTAssertTrue(try accepts(.appAttest, production, productionPlist))
        XCTAssertTrue(try accepts(.appAttest, preview, previewPlist))
        XCTAssertTrue(try accepts(.simulatorDebug, preview, previewPlist))
        XCTAssertFalse(try accepts(.simulatorDebug, production, productionPlist))
        XCTAssertFalse(try accepts(.appAttest, production, previewPlist))
        XCTAssertFalse(try accepts(.appAttest, preview, productionPlist))
        XCTAssertFalse(try accepts(.simulatorDebug, preview, productionPlist))
        XCTAssertFalse(try accepts(.appAttest, nil, productionPlist))
        var other = productionPlist
        other["BUNDLE_ID"] = production + ".other"
        XCTAssertFalse(try accepts(.appAttest, other["BUNDLE_ID"], other))

        for (key, value) in [("GOOGLE_APP_ID", "1:123:ios:bb"), ("GOOGLE_APP_ID", "1:123:ios:cc"),
                             ("PROJECT_ID", "other"), ("GCM_SENDER_ID", "456"), ("API_KEY", "")] {
            var wrong = previewPlist
            wrong[key] = value
            XCTAssertFalse(try accepts(.appAttest, preview, wrong))
            XCTAssertFalse(try accepts(.simulatorDebug, preview, wrong))
        }
        for key in previewPlist.keys {
            var incomplete: [String: Any] = previewPlist
            incomplete.removeValue(forKey: key)
            XCTAssertFalse(try accepts(.simulatorDebug, preview, incomplete))
            incomplete[key] = 123
            XCTAssertFalse(try accepts(.appAttest, preview, incomplete))
        }
        for value in ["", "1:456:ios:aa", "1:123:ios:aa", "1:123:ios:invalid"] {
            var wrong = pins
            wrong["ProductionAppID"] = value
            XCTAssertFalse(try accepts(.appAttest, preview, previewPlist, settings: wrong))
        }
        XCTAssertFalse(try accepts(.appAttest, preview, previewPlist, settings: [:]))
        XCTAssertNil(CatalogAppCheck.options(for: .appAttest, bundleID: production, pins: pins, plist: Data()))
    }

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
        }.pngData().map { SessionPhoto(data: $0) }
        let session = GameSession(game: "Synthetic tie", date: Date(timeIntervalSince1970: 1_700_000_000),
                                  entries: [Entry(playerID: store.me.id, score: "42", isWinner: true),
                                            Entry(playerID: alex.id, score: "42", isWinner: true),
                                            Entry(playerID: bea.id)],
                                  rating: 4, notes: "Synthetic rematch notes", photos: photo.map { [$0] } ?? [])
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

    private func render<V: View>(_ view: V) throws -> Data {
        try withHostedWindow(view) { window in
            try snapshot(window)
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
        var session = GameSession(game: "Synthetic CloudKit asset", notes: "Synthetic notes")
        session.photos = [.legacy(photo, sessionID: session.id)]
        let key = JournalRecordKey.session(session.id)
        let record = CKRecord(recordType: "LedgerRecord", recordID: CKRecord.ID(recordName: key.name))
        let version = JournalVersion.next(after: nil)
        XCTAssertThrowsError(try CloudKitJournal.version(of: record))
        let root = try scratch()
        let staging = root.appendingPathComponent("asset.json")
        let change = JournalChange(key: key, version: version, value: .session(session.withoutPhotos))
        try CloudKitJournal.encode(change, in: record, staging: staging)
        XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), change)
        let legacy = try SyncStorageScenarios.legacySessionValue(session)
        try legacy.write(to: staging, options: .atomic)
        let legacyRecord = CKRecord(recordType: "LedgerRecord", recordID: record.recordID)
        legacyRecord["revision"] = NSNumber(value: version.revision)
        legacyRecord["edit"] = version.edit.uuidString
        legacyRecord["deleted"] = NSNumber(value: false)
        legacyRecord["contents"] = CKAsset(fileURL: staging)
        XCTAssertEqual(try CloudKitJournal.change(from: legacyRecord, key: key).value, .session(session))

        try session.appendPhoto(Data(repeating: 0x10, count: SessionPhoto.maxBytes))
        try session.appendPhoto(Data([0x12, 0x45]))
        session.coverPhotoID = session.photos.last?.id
        session.selectGame(GameTitleSuggestion(name: session.game, bgdb: BGDBReference(id: "base", yearPublished: nil)))
        session.expansions = [SessionExpansion(bgdbID: "linked", name: "Tower"),
                              SessionExpansion(bgdbID: nil, name: "Harbor")]
        let selection = JournalChange(key: key, version: .next(after: version), value: .session(session.withoutPhotos))
        try CloudKitJournal.encode(selection, in: record, staging: staging)
        XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), selection)
        for attachment in session.photos {
            let key = JournalRecordKey.photo(sessionID: session.id, photoID: attachment.id)
            let record = CKRecord(recordType: "LedgerRecord", recordID: CKRecord.ID(recordName: key.name))
            let change = JournalChange(key: key, version: version, value: .photo(attachment))
            let file = root.appendingPathComponent(attachment.id.uuidString)
            try CloudKitJournal.encode(change, in: record, staging: file)
            XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), change)
        }
        XCTAssertThrowsError(try CloudKitJournal.encode(
            JournalChange(key: key, version: version, value: .session(session)), in: record, staging: staging
        ))
        let deleted = JournalChange(key: key, version: .next(after: change.version, deleted: true), value: nil)
        try CloudKitJournal.encode(deleted, in: record, staging: staging)
        XCTAssertNil(record["contents"])
        XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), deleted)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.networkUnavailable)), .offline)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.notAuthenticated)), .signedOut)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.serverRecordChanged)), .conflict)
        XCTAssertEqual(CloudKitJournal.translate(CKError(.quotaExceeded)), .unavailable)
    }

    func testCloudPhotoWithSlashHeavyBase64RoundTripsAtByteLimit() throws {
        let root = try scratch()
        let sessionID = UUID()
        let photos = [
            SessionPhoto(data: Data(repeating: .max, count: SessionPhoto.maxBytes)),
            .legacy(Data(repeating: .max, count: SessionPhoto.maxLegacyBytes), sessionID: sessionID)
        ]
        for photo in photos {
            let key = JournalRecordKey.photo(sessionID: sessionID, photoID: photo.id)
            let record = CKRecord(recordType: "LedgerRecord", recordID: CKRecord.ID(recordName: key.name))
            let change = JournalChange(key: key, version: .next(after: nil), value: .photo(photo))
            let file = root.appendingPathComponent(photo.id.uuidString)
            try CloudKitJournal.encode(change, in: record, staging: file)
            let size = try XCTUnwrap(file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            XCTAssertLessThanOrEqual(size, ((photo.data.count + 2) / 3) * 4 + 1_024)
            XCTAssertEqual(try CloudKitJournal.change(from: record, key: key), change)

            func readPreviousEncoding(_ data: Data) throws -> JournalChange {
                let attachment = SessionPhoto(id: photo.id, position: photo.position, data: data)
                let url = root.appendingPathComponent(UUID().uuidString)
                try JSONEncoder().encode(JournalRecordValue.photo(attachment)).write(to: url)
                record["contents"] = CKAsset(fileURL: url)
                return try CloudKitJournal.change(from: record, key: key)
            }
            XCTAssertEqual(try readPreviousEncoding(photo.data), change)
            // Unescaped Base64 can fit in the file budget even when the image exceeds its byte limit.
            XCTAssertThrowsError(try readPreviousEncoding(Data(repeating: 0, count: photo.data.count + 1))) {
                XCTAssertEqual($0 as? JournalCloudError, .invalidRecord)
            }
        }
    }

    func testPhotoPreparationStripsMetadataAndDownsamples() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 2_400, height: 1_600), format: format).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2_400, height: 1_600))
        }
        let url = try scratch().appendingPathComponent("synthetic-photo.jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1, kCGImagePropertyGPSLatitudeRef: "N"]]
        CGImageDestinationAddImage(destination, try XCTUnwrap(source.cgImage), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let unprepared = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let sourceProperties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(unprepared, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(sourceProperties[kCGImagePropertyGPSDictionary])
        let prepared = try PreparedSessionPhoto(file: url)
        XCTAssertLessThanOrEqual(prepared.data.count, SessionPhoto.maxBytes)
        let original = try XCTUnwrap(UIImage(data: prepared.data)?.cgImage)
        XCTAssertEqual(original.width, PreparedSessionPhoto.maximumDimension)
        let thumbnail = try XCTUnwrap(PreparedSessionPhoto.thumbnail(prepared.data, maximumDimension: 312)?.cgImage)
        XCTAssertEqual(thumbnail.width, 312)
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithData(prepared.data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(jpeg, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
    }

    func testPrivateCloudKitCreatorAliasStillRequiresTheBoundZone() throws {
        let account = "synthetic-account"
        let alias = CKCurrentUserDefaultName
        let zone = CKRecordZone.ID(zoneName: "TabletopLedger-test", ownerName: alias)
        func validate(zone actual: CKRecordZone.ID, creator: String?) throws {
            try CloudKitJournal.validatePrivateRecordScope(recordZone: actual, expectedZone: zone,
                                                           creatorName: creator, ownerName: account)
        }
        for owner in [alias, account] {
            let actual = CKRecordZone.ID(zoneName: zone.zoneName, ownerName: owner)
            XCTAssertNoThrow(try validate(zone: actual, creator: alias))
            XCTAssertNoThrow(try validate(zone: actual, creator: account))
        }
        XCTAssertThrowsError(try validate(zone: zone, creator: "another-account")) {
            XCTAssertEqual($0 as? JournalCloudError, .diagnostic(.creatorMismatch))
        }
        XCTAssertThrowsError(try validate(zone: zone, creator: nil)) {
            XCTAssertEqual($0 as? JournalCloudError, .diagnostic(.creatorMissing))
        }
        let wrongZone = CKRecordZone.ID(zoneName: "different-zone", ownerName: alias)
        let wrongOwner = CKRecordZone.ID(zoneName: zone.zoneName, ownerName: "another-account")
        for actual in [wrongZone, wrongOwner] {
            XCTAssertThrowsError(try validate(zone: actual, creator: alias)) {
                XCTAssertEqual($0 as? JournalCloudError, .diagnostic(.recordScope))
            }
        }
    }

    func testSharedGalleryOptInFollowsPhotoVersionsIndependentlyOfCoverAndRecap() throws {
        let (store, _, original) = try fixture()
        var session = original
        let initial = SessionShareDraft(session: session, journal: store)
        XCTAssertNil(initial.gallery)
        XCTAssertNil(initial.recap.photoIDs)
        XCTAssertNil(initial.source.gallery)
        let data = try XCTUnwrap(session.photos.first?.data)
        var empty = session
        empty.photos = []
        XCTAssertNil(SessionShareDraft(session: empty, journal: store, includePhotos: true).gallery)

        let draft = SessionShareDraft(session: session, journal: store, includePhotos: true)
        let snapshot = try XCTUnwrap(draft.gallery)
        var grant = SharedGalleryGrant(shareName: "first", snapshot: snapshot)
        let first = try XCTUnwrap(grant.tokens.first)
        XCTAssertNotEqual(first, session.photos[0].id)
        XCTAssertNotEqual(first, SharedGalleryGrant(shareName: "second", snapshot: snapshot).tokens.first)

        try session.appendPhoto(data)
        try session.appendPhoto(data)
        try store.save(session, players: [])
        let added = SessionShareDraft(session: session, journal: store, includePhotos: true)
        XCTAssertFalse(added.source.isNewer(than: initial.source))
        let three = try XCTUnwrap(added.gallery)
        grant.reconcile(three)
        let order = grant.tokens
        XCTAssertEqual(order.count, 3)
        XCTAssertEqual(order.first, first)
        XCTAssertEqual(grant.items.map(\.localID), session.photos.map(\.id))
        session.coverPhotoID = session.photos.last?.id
        try store.save(session, players: [])
        grant.reconcile(SessionGallerySnapshot(session: session, journal: store))
        XCTAssertEqual(grant.tokens, order)
        grant.reconcile(snapshot)
        XCTAssertEqual(grant.tokens, order, "Missing private downloads are not deletions")

        var source = added.source
        source.gallery = grant
        let decoded = try JSONDecoder().decode(SessionShareDraft.Source.self, from: JSONEncoder().encode(source))
        XCTAssertEqual(decoded.gallery, grant)
        session.photos.remove(at: 1)
        try store.save(session, players: [])
        grant.reconcile(SessionGallerySnapshot(session: session, journal: store))
        XCTAssertEqual(grant.tokens, [order[0], order[2]])
        grant.reconcile(three)
        XCTAssertEqual(grant.tokens, [order[0], order[2]], "A stale owner device cannot restore a removed photo")
        session.photos = []
        try store.save(session, players: [])
        grant.reconcile(SessionGallerySnapshot(session: session, journal: store))
        XCTAssertEqual(grant.tokens, [])
        try session.appendPhoto(data)
        try store.save(session, players: [])
        grant.reconcile(SessionGallerySnapshot(session: session, journal: store))
        XCTAssertEqual(grant.items.map(\.localID), session.photos.map(\.id))
        XCTAssertFalse(order.contains(grant.tokens[0]))
    }

    func testSharedGalleryHierarchyAddsAndDeletesOnlyMatchingChildren() async throws {
        let (store, _, original) = try fixture()
        let cloud = CloudKitSessionSharing(containerID: "synthetic")
        let zone = CKRecordZone.ID(zoneName: CloudKitSessionSharing.zonePrefix + "synthetic", ownerName: CKCurrentUserDefaultName)
        let root = CKRecord(recordType: CloudKitSessionSharing.recapType,
                            recordID: CKRecord.ID(recordName: "recap-synthetic", zoneID: zone))
        let source = CKRecord(recordType: "LedgerSharedRecapSource",
                              recordID: CKRecord.ID(recordName: "source-recap-synthetic", zoneID: zone))
        let share = CloudKitSessionSharing.makeShare(root: root)
        let draft = SessionShareDraft(session: original, journal: store)
        var stamp = draft.source
        var session = original
        var children: [CKRecord.ID] = []
        func changes() async throws -> (saving: [CKRecord], deleting: [CKRecord.ID]) {
            try await cloud.hierarchyChanges(root: root, source: source, recap: draft.recap, stamp: stamp,
                                             photos: session.photos, children: children, staging: scratch())
        }

        let off = try await changes()
        XCTAssertEqual(off.saving.map(\.recordID), [root.recordID, source.recordID])
        XCTAssertNil(try CloudKitSessionSharing.recap(from: root).photoIDs)
        let bytes = try XCTUnwrap(session.photos.first?.data)
        try session.appendPhoto(bytes)
        try session.appendPhoto(bytes)
        try store.save(session, players: [])
        stamp.gallery = SharedGalleryGrant(shareName: share.recordID.recordName,
                                           snapshot: SessionGallerySnapshot(session: session, journal: store))
        let enabled = try await changes()
        let tokens = try XCTUnwrap(CloudKitSessionSharing.recap(from: root).photoIDs)
        XCTAssertEqual(tokens.count, 3)
        children = tokens.map { SharedPhotoAsset.id($0, root: root.recordID) }
        XCTAssertEqual(enabled.saving.dropFirst(2).map(\.recordID), children)
        XCTAssertTrue(enabled.deleting.isEmpty)
        XCTAssertNil(source.share)
        XCTAssertNil(source.parent)
        XCTAssertEqual(source.allKeys(), ["source"])
        XCTAssertFalse(enabled.saving.contains { $0 is CKShare }, "An existing invitation is not replaced")

        session.photos.remove(at: 1)
        try session.appendPhoto(bytes)
        try store.save(session, players: [])
        stamp.gallery?.reconcile(SessionGallerySnapshot(session: session, journal: store))
        let edited = try await changes()
        let next = try XCTUnwrap(CloudKitSessionSharing.recap(from: root).photoIDs)
        XCTAssertEqual(next.count, 3)
        XCTAssertEqual(Array(next.prefix(2)), [tokens[0], tokens[2]])
        XCTAssertEqual(edited.deleting, [children[1]])
        XCTAssertEqual(edited.saving.dropFirst(2).map(\.recordID), [SharedPhotoAsset.id(next[2], root: root.recordID)])

        children = next.map { SharedPhotoAsset.id($0, root: root.recordID) }
        stamp.gallery = nil
        let disabled = try await changes()
        XCTAssertEqual(Set(disabled.deleting), Set(children))
        XCTAssertEqual(disabled.saving.map(\.recordID), [root.recordID, source.recordID])
        XCTAssertEqual(try CloudKitSessionSharing.recap(from: root), draft.recap)
    }

    func testSharedGalleryRendersLoadingSingleAndRetryWithoutRemovingRecap() throws {
        let (store, _, session) = try fixture()
        let cache = ReceivedGallery()
        let token = UUID()
        cache.update([token])
        let view = VStack {
            SharedRecapCard(recap: SharedSessionRecap(session: session, playerName: store.name))
            ReceivedGalleryView(gallery: cache, offline: false)
        }
        let loading = try render(view)
        cache.finish(token, data: nil, attempt: cache.attempt)
        let unavailable = try render(view)
        XCTAssertNotEqual(loading, unavailable)
        cache.retry()
        cache.finish(token, data: try XCTUnwrap(session.photos.first?.data), attempt: cache.attempt)
        XCTAssertNotEqual(try render(view), unavailable)
        XCTAssertEqual(cache.available.map(\.id), [token])
        XCTAssertFalse(SessionPhotoPage(photos: cache.available, selected: token).showsControls)
    }

    func testSharedGalleryUsesOnlyOpaqueTokensAndParentedSanitizedAssets() async throws {
        let (store, _, session) = try fixture()
        let draft = SessionShareDraft(session: session, journal: store, includePhotos: true)
        let photo = try XCTUnwrap(session.photos.first)
        let grant = SharedGalleryGrant(shareName: "synthetic", snapshot: try XCTUnwrap(draft.gallery))
        let token = try XCTUnwrap(grant.tokens.first)
        let zone = CKRecordZone.ID(zoneName: CloudKitSessionSharing.zonePrefix + "synthetic", ownerName: CKCurrentUserDefaultName)
        let root = CKRecord(recordType: CloudKitSessionSharing.recapType,
                            recordID: CKRecord.ID(recordName: "recap-synthetic", zoneID: zone))
        var recap = draft.recap
        recap.photoIDs = grant.tokens
        try CloudKitSessionSharing.encode(recap, into: root)
        let bytes = try XCTUnwrap(root["recap"] as? Data)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["game", "day", "players", "photoIDs"])
        XCTAssertEqual(json["photoIDs"] as? [String], [token.uuidString])
        XCTAssertEqual(try CloudKitSessionSharing.recap(from: root), recap)
        for value in [photo.id.uuidString, session.id.uuidString, session.notes, store.me.id.uuidString] {
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains(value))
        }
        let child = try await SharedPhotoAsset.makeRecord(photo: photo, token: token, root: root.recordID, directory: scratch())
        XCTAssertEqual(child.parent?.recordID, root.recordID)
        XCTAssertEqual(child.parent?.action, CKRecord.ReferenceAction.none)
        XCTAssertEqual(child.recordID.zoneID, root.recordID.zoneID)
        XCTAssertFalse(child.recordID.recordName.contains(photo.id.uuidString))
        XCTAssertEqual(child.allKeys(), ["image"])
        XCTAssertNotNil(child["image"] as? CKAsset)
        let image = try await SharedPhotoAsset.read(child, token: token, root: root.recordID)
        XCTAssertNotNil(UIImage(data: image))
        XCTAssertEqual(image.prefix(2), Data([0xff, 0xd8]))
        XCTAssertLessThanOrEqual(image.count, SessionPhoto.maxBytes)
        child.parent = nil
        do {
            _ = try await SharedPhotoAsset.read(child, token: token, root: root.recordID)
            XCTFail("An unrelated asset must not appear under this recap")
        } catch JournalCloudError.invalidRecord {}
        for invalid in [[token, token], (0...SessionPhoto.limit).map({ _ in UUID() })] {
            recap.photoIDs = invalid
            root["recap"] = try JSONEncoder().encode(recap)
            XCTAssertThrowsError(try CloudKitSessionSharing.recap(from: root))
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func testSharedGalleryCachesOnlyVisiblePhotosAndIgnoresLateDownloads() async throws {
        let (store, _, session) = try fixture()
        let sharing = SessionSharing(journal: store, containerID: nil, removalsURL: try scratch().appending(path: "hidden.json"))
        let zone = CKRecordZone.ID(zoneName: "synthetic", ownerName: "owner")
        let tokens = [UUID(), UUID(), UUID()]
        func received(_ ids: [UUID]?) -> ReceivedSession {
            var recap = SharedSessionRecap(session: session, playerName: store.name)
            recap.photoIDs = ids
            return ReceivedSession(id: "fixture", zone: zone, recap: recap)
        }
        let id = try await sharing.accept(.fixture(received(nil)))
        XCTAssertNil(sharing.galleries[id])
        sharing.simulateRefresh([received(tokens)])
        let cache = try XCTUnwrap(sharing.galleries[id])
        let firstAttempt = cache.attempt
        cache.finish(tokens[2], data: Data([3]), attempt: firstAttempt)
        cache.finish(tokens[1], data: nil, attempt: firstAttempt)
        cache.finish(tokens[0], data: Data([1]), attempt: firstAttempt)
        await sharing.connectivityChanged(connected: false)
        XCTAssertTrue(sharing.offline)
        XCTAssertEqual(cache.failed, [tokens[1]])
        XCTAssertEqual(cache.available.map(\.data), [Data([1]), Data([3])])
        await sharing.connectivityChanged(connected: true)
        XCTAssertTrue(cache.failed.isEmpty)
        cache.finish(tokens[1], data: Data([2]), attempt: cache.attempt)
        XCTAssertEqual(cache.available.map(\.id), tokens)
        sharing.simulateRefresh([received([tokens[2], tokens[0]])])
        XCTAssertEqual(cache.available.map(\.data), [Data([3]), Data([1])])
        cache.finish(tokens[1], data: Data([2]), attempt: firstAttempt)
        XCTAssertNil(cache.images[tokens[1]])
        sharing.simulateRefresh([received(nil)])
        XCTAssertTrue(cache.images.isEmpty)
        XCTAssertNil(sharing.galleries[id])
        XCTAssertTrue(sharing.receivedIDs.contains(id))

        for action in ["remove", "revoke", "account"] {
            _ = try await sharing.accept(.fixture(received(tokens)))
            let active = try XCTUnwrap(sharing.galleries[id])
            let attempt = active.attempt
            active.finish(tokens[0], data: Data([1]), attempt: attempt)
            if action == "remove" { try await sharing.removeFromView(id) }
            else if action == "revoke" { sharing.simulateRefresh([]) }
            else { sharing.accountChanged() }
            active.finish(tokens[1], data: Data([2]), attempt: attempt)
            XCTAssertTrue(active.images.isEmpty)
            XCTAssertTrue(sharing.galleries.isEmpty)
            XCTAssertTrue(sharing.received.isEmpty)
        }
    }
    #endif

    func testCloudKitSessionShareUsesAnIsolatedRecapAndPrivateReadOnlyOptions() throws {
        let (store, _, session) = try fixture()
        let draft = SessionShareDraft(session: session, journal: store)
        let zone = CKRecordZone.ID(zoneName: CloudKitSessionSharing.zonePrefix + "synthetic", ownerName: CKCurrentUserDefaultName)
        let root = CKRecord(recordType: CloudKitSessionSharing.recapType,
                            recordID: CKRecord.ID(recordName: "recap-synthetic", zoneID: zone))
        try CloudKitSessionSharing.encode(draft.recap, into: root)
        XCTAssertEqual(root.allKeys(), ["recap"])
        XCTAssertNil(root.parent)
        XCTAssertEqual(try CloudKitSessionSharing.recap(from: root), draft.recap)

        let share = CloudKitSessionSharing.makeShare(root: root)
        XCTAssertEqual(share.publicPermission, .none)
        XCTAssertEqual(share[CKShare.SystemFieldKey.title] as? String, "Tabletop Ledger session")
        XCTAssertNil(share[CKShare.SystemFieldKey.thumbnailImageData])
        XCTAssertEqual(SessionSharing.managementPermissions, [.allowPrivate, .allowReadOnly])

        share.publicPermission = .readOnly
        XCTAssertThrowsError(try CloudKitSessionSharing.privateShare(share))
        root["notes"] = session.notes
        XCTAssertThrowsError(try CloudKitSessionSharing.encode(draft.recap, into: root))
        XCTAssertThrowsError(try CloudKitSessionSharing.recap(from: root))
        let wrongZone = CKRecordZone.ID(zoneName: "TabletopLedger-private", ownerName: CKCurrentUserDefaultName)
        let privateRecord = CKRecord(recordType: CloudKitSessionSharing.recapType,
                                     recordID: CKRecord.ID(recordName: "recap-synthetic", zoneID: wrongZone))
        XCTAssertThrowsError(try CloudKitSessionSharing.encode(draft.recap, into: privateRecord))

        var edited = session
        edited.entries[0].score = "96"
        try store.save(edited, players: [])
        let newer = SessionShareDraft(session: edited, journal: store, keepingDay: draft.recap.day)
        XCTAssertTrue(newer.source.isNewer(than: draft.source))
        XCTAssertFalse(draft.source.isNewer(than: newer.source))
        XCTAssertEqual(newer.recap.players[0].score, "96")
        XCTAssertEqual(newer.recap.day, draft.recap.day)
    }

    #if DEBUG && targetEnvironment(simulator)
    private final class SyntheticParticipationStore: ParticipationStorage {
        var saved: [String: ParticipationChoice] = [:]
        var offline = false

        func choices(for ids: Set<String>, account: CKRecord.ID) async throws -> [String: ParticipationChoice] {
            if offline { throw JournalCloudError.offline }
            return saved.filter { ids.contains($0.key) }
        }

        func saveChoice(_ choice: ParticipationChoice, for id: String, replacing previous: ParticipationChoice?,
                        account: CKRecord.ID) async throws {
            if offline { throw JournalCloudError.offline }
            guard saved[id] == previous else { throw JournalCloudError.conflict }
            saved[id] = choice
        }
    }

    func testConnectionBindingNeedsBothAccountsAndIndependentAcceptance() throws {
        let (store, player, session) = try fixture()
        let owner = CKRecord.ID(recordName: "owner-account")
        let guest = CKRecord.ID(recordName: "guest-account")
        let other = CKRecord.ID(recordName: "other-account")
        let offer = SharedSessionRecap.ConnectionOffer(id: UUID(), url: URL(string: "https://example.invalid")!)
        let binding = ConnectionBinding(offer: offer, shareName: "link-share",
            accounts: CloudKitSessionSharing.opaqueKey([owner.recordName, guest.recordName, offer.id.uuidString]))
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: session.entries[1].id, playerID: player.id,
                                                      recipient: "recap-participant", connection: binding)
        func state(_ status: CKShare.ParticipantAcceptanceStatus, participant: CKRecord.ID? = nil,
                   account: CKRecord.ID? = nil, target: CKRecord.ID? = nil) -> OwnerConnection.State? {
            CloudKitSessionSharing.connectionState(binding: binding, account: account ?? owner,
                guest: target ?? guest, participant: participant, status: status)
        }
        XCTAssertEqual(CloudKitSessionSharing.connectionState(binding: nil, account: owner, guest: guest,
            participant: nil, status: .accepted), .available, "Accepting the recap alone never connects")
        XCTAssertEqual(state(.pending, participant: guest), .pending)
        XCTAssertEqual(state(.accepted, participant: guest), .connected)
        XCTAssertNil(state(.unknown, participant: guest))
        XCTAssertNil(state(.removed, participant: guest))
        XCTAssertNil(state(.accepted))
        XCTAssertNil(state(.accepted, participant: other))
        XCTAssertNil(state(.accepted, participant: guest, account: other))
        XCTAssertNil(state(.accepted, participant: other, target: other))
        XCTAssertNil(state(.accepted, participant: owner, target: owner))
        let draft = SessionShareDraft(session: session, journal: store, nomination: nomination)
        let bytes = try JSONEncoder().encode(draft.source)
        let copy = try JSONDecoder().decode(SessionShareDraft.Source.self, from: bytes)
        XCTAssertEqual(copy.nomination, nomination)
        let zone = CKRecordZone.ID(zoneName: "fixture", ownerName: owner.recordName)
        let markerID = offer.markerID(proposal: nomination.id, zone: zone)
        let marker = CKRecord(recordType: CloudKitSessionSharing.markerType, recordID: markerID)
        let records = [markerID.recordName: marker]
        XCTAssertEqual(CloudKitSessionSharing.connectionMarker(nomination, zone: zone, records: records)?.recordID, markerID)
        XCTAssertNil(CloudKitSessionSharing.connectionMarker(nomination, zone: other.zoneID, records: records))
        let incorrect = CKRecord(recordType: CloudKitSessionSharing.recapType, recordID: markerID)
        XCTAssertNil(CloudKitSessionSharing.connectionMarker(nomination, zone: zone, records: [markerID.recordName: incorrect]))
        marker.setParent(CKRecord.ID(recordName: "unexpected", zoneID: zone))
        XCTAssertNil(CloudKitSessionSharing.connectionMarker(nomination, zone: zone, records: records))
        let viewer = ReceivedSession(id: "viewer", zone: zone, recap: draft.recap, recipientKey: "other")
        XCTAssertNil(viewer.recap.connectionOffer)
        let actual = ReceivedSession(id: "guest", zone: zone, recap: draft.recap, recipientKey: nomination.recipient)
        XCTAssertEqual(actual.recap.connectionOffer, offer)
        let publicBytes = try JSONEncoder().encode(actual.recap)
        let text = String(decoding: publicBytes, as: UTF8.self)
        for value in [binding.accounts, binding.shareName, guest.recordName, owner.recordName,
                      player.id.uuidString, session.entries[1].id.uuidString, session.id.uuidString] {
            XCTAssertFalse(text.contains(value))
        }
        XCTAssertNotEqual(offer.markerID(proposal: nomination.id, zone: zone), offer.markerID(proposal: UUID(), zone: zone))
        var reordered = session
        reordered.entries.swapAt(0, 1)
        let moved = SessionShareDraft(session: reordered, journal: store, nomination: copy.nomination)
        XCTAssertEqual(moved.recap.connectionOffer, offer)
        XCTAssertEqual(moved.recap.proposal?.row, 0)
        reordered.entries[0] = Entry(playerID: player.id)
        let replacement = SessionShareDraft(session: reordered, journal: store, nomination: copy.nomination)
        XCTAssertNil(replacement.recap.connectionOffer)
        XCTAssertNil(replacement.source.nomination)
    }

    func testNamedInvitationRequiresOneCurrentEntryForTheConnectedPlayer() throws {
        let (owner, player, original) = try fixture()
        let previous = SessionShareDraft.Nomination(id: UUID(), entryID: original.entries[1].id,
                                                     playerID: player.id, recipient: "previous-participant")
        let guest = CKRecord.ID(recordName: "synthetic-guest")
        let pending = OwnerConnection(id: original.id, nomination: previous, recipient: guest, state: .pending)
        let connected = OwnerConnection(id: original.id, nomination: previous, recipient: guest, state: .connected)
        let namesake = Player(name: player.name)
        var session = GameSession(game: "Willow Crossing", entries: [
            Entry(playerID: owner.me.id), Entry(playerID: namesake.id), Entry(playerID: player.id)
        ])
        try owner.save(session, players: [namesake])
        XCTAssertNil(pending.invitation(in: session))
        let invitation = try XCTUnwrap(connected.invitation(in: session))
        var draft = InvitationDraft()
        let connections = [player.id: connected]
        draft.toggle(session.entries[2], connections: connections)
        func selection() throws -> InvitationGroup.Guest {
            let review = try draft.review(session: session, journal: owner, existing: nil,
                                          connections: connections, includePhotos: false)
            return try XCTUnwrap(review.additions.first)
        }
        let nomination = try XCTUnwrap(selection().suggestion)
        XCTAssertEqual(nomination.playerID, player.id)
        XCTAssertEqual(nomination.entryID, session.entries[2].id)
        XCTAssertNotEqual(nomination.id, previous.id)
        XCTAssertNil(nomination.recipient)
        XCTAssertNil(nomination.connection)
        session.entries.swapAt(1, 2)
        XCTAssertEqual(connected.invitation(in: session), invitation)
        XCTAssertEqual(try selection().row(in: session), 1)
        session.entries.append(Entry(playerID: player.id))
        XCTAssertNil(connected.invitation(in: session))
        XCTAssertThrowsError(try selection())
        session.entries.removeLast()
        session.entries[1] = Entry(playerID: player.id)
        XCTAssertNotEqual(connected.invitation(in: session), invitation)
        XCTAssertThrowsError(try selection())
        XCTAssertNil(SessionShareDraft(session: session, journal: owner, nomination: nomination).source.nomination)
        session.entries[1].id = session.entries[2].id
        XCTAssertNil(connected.invitation(in: session))
        session.entries.remove(at: 1)
        XCTAssertNil(connected.invitation(in: session), "A namesake cannot take the missing player's place")
    }

    func testNamedInvitationBindsOnlyTheNewParticipantAndWaitsForConfirmation() async throws {
        let (owner, player, original) = try fixture()
        let host = CKRecord.ID(recordName: "synthetic-owner")
        let guest = CKRecord.ID(recordName: "synthetic-viewer")
        let offer = SharedSessionRecap.ConnectionOffer(id: UUID(), url: URL(string: "https://example.invalid")!)
        let binding = ConnectionBinding(offer: offer, shareName: "previous-link",
            accounts: CloudKitSessionSharing.opaqueKey([host.recordName, guest.recordName, offer.id.uuidString]))
        let previous = SessionShareDraft.Nomination(id: UUID(), entryID: original.entries[1].id,
            playerID: player.id, recipient: "previous-participant", connection: binding)
        let state = try XCTUnwrap(CloudKitSessionSharing.connectionState(binding: binding, account: host,
            guest: guest, participant: guest, status: .accepted))
        let link = OwnerConnection(id: original.id, nomination: previous, recipient: guest, state: state)
        let session = try XCTUnwrap(owner.data.sessions.first { $0.id != original.id })
        let connections = OwnerConnection.confirmed([link])
        var draft = InvitationDraft()
        let entry = session.entries[1]
        draft.toggle(entry, connections: connections)
        let zone = CKRecordZone.ID(zoneName: "LedgerSessionShares-test", ownerName: host.recordName)
        let share = CKRecord.ID(recordName: "new-share", zoneID: zone)
        let key = CloudKitSessionSharing.recipientKey(shareID: share, participantID: "new-participant")
        let preview = SessionShareDraft(session: session, journal: owner).recap(for: share)
        func boundGuest() throws -> InvitationGroup.Guest {
            var group = try draft.review(session: session, journal: owner, existing: nil,
                                         connections: connections, includePhotos: false).group
            let selected = try XCTUnwrap(group.guests.first)
            XCTAssertNil(selected.recap(from: preview, session: session).proposal)
            let target = try CloudKitSessionSharing.invitationBinding(shareID: share, participantID: "new-participant")
            try group.bind(target, to: selected)
            return group.guests[0]
        }
        let invited = try boundGuest()
        let sent = invited.recap(from: preview, session: session)
        XCTAssertEqual(invited.boundNomination?.recipient, key)
        XCTAssertNil(invited.boundNomination?.connection)
        XCTAssertEqual(sent.proposal?.id, invited.suggestion?.id)
        let refreshed = SessionShareDraft(session: session, journal: owner, nomination: invited.boundNomination)
        XCTAssertEqual(sent, refreshed.recap(for: share))
        XCTAssertNil(sent.connectionOffer)
        XCTAssertThrowsError(try CloudKitSessionSharing.invitationBinding(shareID: share, participantID: ""))
        draft.players[entry.id]?.viewOnly = true
        let viewOnly = try boundGuest()
        XCTAssertNil(viewOnly.boundNomination)
        XCTAssertNil(viewOnly.recap(from: preview, session: session).proposal)
        let other = ReceivedSession(id: "other", zone: share.zoneID, recap: sent, recipientKey: previous.recipient)
        XCTAssertNil(other.recap.proposal)

        let directory = try scratch()
        let viewer = JournalStore(url: directory.appending(path: "viewer.json"))
        let sharing = SessionSharing(journal: viewer, containerID: nil, removalsURL: directory.appending(path: "hidden"),
                                     choiceStore: SyntheticParticipationStore())
        let received = ReceivedSession(id: "new", zone: share.zoneID, recap: sent, recipientKey: key)
        _ = try await sharing.accept(.fixture(received))
        let pending = try XCTUnwrap(sharing.participation(for: received, calendar: .current))
        XCTAssertEqual(pending.proposal.row, 1)
        XCTAssertEqual(pending.player.displayName, player.name)
        XCTAssertTrue(sharing.confirmedPlays(calendar: .current).isEmpty)
        try await sharing.decide(pending, include: true, calendar: .current)
        XCTAssertEqual(sharing.confirmedPlays(calendar: .current).map(\.id), [received.id])
        XCTAssertEqual(sharing.playerLinks(for: received).proposedRow, 1)
    }

    func testConnectionLifecycleFailsClosedAndLeavesSharingAndStatsIntact() async throws {
        let (store, player, session) = try fixture()
        let sharing = SessionSharing(journal: store, containerID: nil)
        let guest = CKRecord.ID(recordName: "synthetic-guest")
        func link(_ state: OwnerConnection.State, for saved: GameSession) -> OwnerConnection {
            let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: saved.entries[1].id,
                                                          playerID: player.id, recipient: "bound")
            return OwnerConnection(id: saved.id, nomination: nomination, recipient: guest, state: state)
        }
        let request = link(.available, for: session)
        sharing.simulateOwner(session.id, photoCount: 1, connection: request)
        XCTAssertEqual(sharing.candidate(for: session), request)
        try await sharing.updateConnection(request)
        XCTAssertEqual(sharing.ownerConnections.first?.state, .pending)
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        let confirmed = link(.connected, for: session)
        sharing.simulateOwner(session.id, photoCount: 1, connection: confirmed)
        XCTAssertEqual(sharing.connectedPlayerIDs, [player.id])
        let replacement = link(.connected, for: session)
        sharing.simulateOwner(session.id, photoCount: 1, connection: replacement)
        XCTAssertNotEqual(sharing.connectionsByPlayer[player.id]?.requestID, confirmed.requestID)
        do {
            try await sharing.updateConnection(confirmed)
            XCTFail("A stale disconnect must not affect a replacement connection")
        } catch { XCTAssertEqual(error as? JournalCloudError, .conflict) }
        sharing.simulateOwner(session.id, photoCount: 1, connection: confirmed)
        let second = try XCTUnwrap(store.data.sessions.first(where: { $0.id != session.id }))
        sharing.simulateOwner(second.id, photoCount: nil, connection: link(.available, for: second))
        XCTAssertNil(sharing.candidate(for: second))
        sharing.simulateOwner(second.id, photoCount: nil, connection: link(.connected, for: second))
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty, "Conflicting records must be resolved before reuse")
        sharing.simulateOwner(second.id, photoCount: nil)
        try await sharing.updateConnection(confirmed)
        XCTAssertEqual(sharing.legacyShares[session.id]?.photoCount, 1)
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        XCTAssertTrue(sharing.confirmedPlays(calendar: .current).isEmpty)
        sharing.simulateOwner(session.id, photoCount: 1, connection: confirmed)
        await sharing.connectivityChanged(connected: false)
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        await sharing.connectivityChanged(connected: true)
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        sharing.simulateOwner(session.id, photoCount: 1, connection: confirmed)
        sharing.accountChanged()
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        do {
            try await sharing.updateConnection(confirmed)
            XCTFail("An old settings action survived an account switch")
        } catch { XCTAssertEqual(error as? JournalCloudError, .conflict) }
        sharing.simulateOwner(session.id, photoCount: 1, connection: confirmed)
        var replaced = session
        replaced.entries[1] = Entry(playerID: player.id)
        try store.save(replaced, players: [])
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        try store.save(session, players: [])
        try store.enableSync(account: "different-journal-account")
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
    }

    private func groupFixture() throws -> (JournalStore, GameSession, InvitationGroup) {
        let owner = JournalStore(url: try scratch().appending(path: "owner.json"))
        let guests = [Player(name: "Robin"), Player(name: "Robin"), Player(name: "Ash")]
        let session = GameSession(game: "Willow Crossing", entries: [
            Entry(playerID: owner.me.id, score: "61"),
            Entry(playerID: guests[0].id, score: "87", isWinner: true),
            Entry(playerID: guests[1].id, score: "72"),
            Entry(playerID: guests[2].id)
        ], notes: "Private test note")
        try owner.save(session, players: guests)
        var group = InvitationGroup()
        for address in ["elm@example.com", "oak@example.com", "ivy@example.com"] { try group.add(address) }
        for index in 0...1 {
            try group.suggest(session.entries[index + 1], to: group.guests[index], session: session, ownerID: owner.me.id)
        }
        return (owner, session, group)
    }

    private func bindGuests(_ group: inout InvitationGroup) throws {
        for (index, guest) in group.guests.enumerated() {
            let share = CKRecord.ID(recordName: "share-\(index)")
            let key = CloudKitSessionSharing.recipientKey(shareID: share, participantID: "guest-\(index)")
            try group.bind(.init(shareName: share.recordName, recipientKey: key), to: guest)
        }
    }

    func testPlayerFirstReviewBindsVerifiedEntryAndRejectsStaleConnection() async throws {
        let (store, session, _) = try groupFixture()
        let sharing = SessionSharing(journal: store, containerID: nil)
        let first = session.entries[1], other = session.entries[2] // two different Robins
        let source = GameSession(game: "Earlier", entries: [Entry(playerID: store.me.id), Entry(playerID: first.playerID)])
        try store.save(source, players: [])
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: source.entries[1].id,
                                                      playerID: first.playerID, recipient: "original")
        let link = OwnerConnection(id: source.id, nomination: nomination, recipient: CKRecord.ID(recordName: "guest"),
                                   state: .connected)
        sharing.simulateOwner(source.id, photoCount: nil, connection: link)
        var draft = InvitationDraft()
        func review() throws -> InvitationReview {
            try draft.review(session: session, journal: store, existing: nil,
                             connections: sharing.connectionsByPlayer, includePhotos: false)
        }
        XCTAssertEqual(draft.count, 0)
        XCTAssertThrowsError(try review())
        draft.toggle(first, connections: sharing.connectionsByPlayer)
        let single = try review()
        let guest = try XCTUnwrap(single.additions.first)
        XCTAssertEqual(single.targets[guest.id], link)
        XCTAssertNil(guest.email)
        XCTAssertEqual(guest.row(in: session), 1)
        draft.players[first.id]?.viewOnly = true
        let viewer = try review()
        XCTAssertNotNil(viewer.targets.values.first)
        XCTAssertNil(viewer.additions.first?.suggestion)
        draft.players[first.id]?.viewOnly = false
        draft.toggle(other, connections: sharing.connectionsByPlayer)
        XCTAssertNil(draft.players[other.id]?.connection)
        draft.players[other.id]?.email = "bad"
        XCTAssertThrowsError(try review())
        draft.players[other.id]?.email = " oak@example.org "
        try draft.viewers.add("OAK@example.org")
        XCTAssertThrowsError(try review()) { XCTAssertEqual($0 as? InvitationGroup.Problem, .duplicate) }
        draft.viewers = InvitationGroup()
        try draft.viewers.add("viewer@example.org")
        let mixed = try review()
        XCTAssertEqual(mixed.additions.map { $0.row(in: session) }, [1, 2, nil])
        XCTAssertEqual(mixed.additions.map(\.email), [nil, "oak@example.org", "viewer@example.org"])
        XCTAssertEqual(mixed.targets.count, 1)
        XCTAssertNil(sharing.groups[session.id])
        XCTAssertEqual(sharing.legacyShares[source.id]?.connection, link)
        try await sharing.updateConnection(link)
        XCTAssertThrowsError(try review())
        do {
            try await sharing.createInvitations(mixed)
            XCTFail("A disconnected account must not receive a reviewed invitation")
        } catch JournalCloudError.conflict { }
        XCTAssertNil(sharing.groups[session.id])
        XCTAssertNotNil(sharing.legacyShares[source.id], "Disconnect leaves the original recap intact")
        draft = InvitationDraft()
        draft.toggle(first, connections: sharing.connectionsByPlayer)
        XCTAssertNil(draft.players[first.id]?.connection)
        draft.players[first.id]?.email = "again@example.org"
        var fresh = try review().group
        try bindGuests(&fresh)
        let invited = fresh.guests[0]
        sharing.simulateOwner(session.id, photoCount: nil, group: fresh)
        XCTAssertNil(sharing.candidate(for: session, guestID: invited.id))
        let accepted = OwnerConnection(id: session.id, nomination: try XCTUnwrap(invited.boundNomination),
                                       recipient: link.recipient, state: .available, guestID: invited.id)
        sharing.simulateOwner(session.id, photoCount: nil, group: fresh, statuses: [invited.id: .accepted],
                              guestConnections: [invited.id: accepted])
        XCTAssertEqual(sharing.candidate(for: session, guestID: invited.id), accepted)
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        try await sharing.updateConnection(accepted)
        XCTAssertEqual(sharing.groups[session.id]?.guestConnections[invited.id]?.state, .pending)
        XCTAssertTrue(sharing.connectedPlayerIDs.isEmpty)
        XCTAssertEqual(sharing.groups[session.id]?.group, fresh)
        let confirmed = OwnerConnection(id: session.id, nomination: accepted.nomination, recipient: link.recipient,
                                        state: .connected, guestID: invited.id)
        sharing.simulateOwner(session.id, photoCount: nil, group: fresh, statuses: [invited.id: .accepted],
                              guestConnections: [invited.id: confirmed])
        XCTAssertEqual(sharing.connectionsByPlayer[first.playerID], confirmed)
        XCTAssertNil(sharing.connectionsByPlayer[other.playerID])
        try await sharing.updateConnection(confirmed)
        XCTAssertTrue(sharing.connectionsByPlayer.isEmpty)
        XCTAssertEqual(sharing.groups[session.id]?.group, fresh)
        XCTAssertEqual(sharing.invitationStatuses(for: session.id), [invited.id: .accepted])
        XCTAssertEqual(sharing.candidate(for: session, guestID: invited.id), accepted)
        XCTAssertNotNil(sharing.legacyShares[source.id])
    }

    func testConnectionOfferStaysWithOneGuestAndDoesNotReplaceProposals() throws {
        var (store, session, group) = try groupFixture()
        try bindGuests(&group)
        let preview = SessionShareDraft(session: session, journal: store).recap
        let first = group.guests[0], second = group.guests[1]
        let offer = SharedSessionRecap.ConnectionOffer(id: UUID(), url: URL(string: "https://example.invalid")!)
        let binding = ConnectionBinding(offer: offer, shareName: "consent-marker", accounts: "private-digest")
        try group.setConnection(binding, for: second)
        XCTAssertThrowsError(try group.setConnection(binding, for: group.guests[2]))
        let selected = group.guests[1]
        XCTAssertEqual(selected.boundNomination?.recipient, second.binding?.recipientKey)
        XCTAssertEqual(selected.boundNomination?.id, second.suggestion?.id)
        let payload = selected.recap(from: preview, session: session)
        XCTAssertEqual(payload.connectionOffer, offer)
        XCTAssertEqual(payload.proposal, second.recap(from: preview, session: session).proposal)
        XCTAssertNil(first.recap(from: preview, session: session).connectionOffer)
        XCTAssertNil(group.guests[2].recap(from: preview, session: session).connectionOffer)
        let encoded = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
        XCTAssertFalse(encoded.contains(binding.accounts))
        XCTAssertFalse(encoded.contains(binding.shareName))
        let wrong = ReceivedSession(id: "other", zone: CKRecordZone.default().zoneID, recap: payload,
                                    recipientKey: first.binding?.recipientKey)
        XCTAssertNil(wrong.recap.connectionOffer)
        XCTAssertNil(wrong.recap.proposal)
        var later = InvitationDraft()
        try later.viewers.add("extra@example.org")
        let previous = OwnedSessionShare(id: CKRecord.ID(recordName: "original"), photoCount: 1, group: group,
                                         invitationStatuses: [first.id: .accepted, second.id: .accepted])
        let review = try later.review(session: session, journal: store, existing: previous, connections: [:],
                                      includePhotos: false)
        XCTAssertEqual(review.additions.count, 1)
        XCTAssertTrue(review.includePhotos)
        XCTAssertEqual(Array(review.group.guests.prefix(3)), group.guests)
        XCTAssertEqual(review.group.guests[1].recap(from: preview, session: session), payload)
        try group.setConnection(nil, for: selected)
        XCTAssertEqual(group.guests[1], second)
        try group.setConnection(binding, for: second)
        session.entries.swapAt(1, 2)
        group.reconcile(session: session, ownerID: store.me.id)
        XCTAssertEqual(group.guests[1].boundNomination?.connection, binding)
        try group.suggest(nil, to: group.guests[1], session: session, ownerID: store.me.id)
        XCTAssertNil(group.guests[1].boundNomination)
        XCTAssertNil(group.guests[1].recap(from: preview, session: session).connectionOffer)
        XCTAssertEqual(group.guests[0], first)
    }

    func testLegacyAndAddressedInvitationSourcesRemainIndependent() async throws {
        var (store, session, group) = try groupFixture()
        let cloud = CloudKitSessionSharing(containerID: "synthetic")
        let account = CKRecord.ID(recordName: "owner")
        let canonical = cloud.rootID(session.id, account: account)
        let original = cloud.sourceID(for: canonical)
        let sibling = cloud.additionalSourceID(for: canonical)
        XCTAssertNotEqual(original, sibling)
        let stamp = CKRecord(recordType: "LedgerSharedRecapSource", recordID: original)
        let root = CKRecord(recordType: CloudKitSessionSharing.recapType, recordID: canonical)
        let share = CloudKitSessionSharing.makeShare(root: root)
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: session.entries[3].id,
                                                      playerID: session.entries[3].playerID, recipient: "original")
        let legacy = SessionShareDraft(session: session, journal: store, nomination: nomination)
        try cloud.encode(legacy.source, into: stamp)
        try CloudKitSessionSharing.encode(legacy.recap(for: share.recordID), into: root)
        let records = [canonical.recordName: root, original.recordName: stamp]
        XCTAssertEqual(try cloud.groupSourceID(for: canonical, records: records), sibling)
        XCTAssertEqual(try cloud.groupSourceID(for: canonical, records: [:]), original)
        let originalBytes = stamp["source"] as? Data
        let originalPayload = root["recap"] as? Data
        let draft = SessionShareDraft(session: session, journal: store)
        var next = draft.source
        let guestRoots = group.guests.map {
            CKRecord(recordType: CloudKitSessionSharing.recapType,
                     recordID: CloudKitSessionSharing.guestRoot($0, canonical: canonical))
        }
        let links = guestRoots.map(CloudKitSessionSharing.makeShare(root:))
        for (index, link) in links.enumerated() {
            try group.bind(.init(shareName: link.recordID.recordName, recipientKey: "recipient-\(index)"),
                           to: group.guests[index])
        }
        next.group = group
        let added = CKRecord(recordType: "LedgerSharedRecapSource", recordID: sibling)
        try cloud.encode(next, into: added)
        let changes = try await cloud.groupHierarchyChanges(canonical: canonical, stamp: next, session: session,
                                                            draft: draft, records: records,
                                                            additions: guestRoots + links, staging: scratch())
        XCTAssertTrue(changes.deleting.isEmpty)
        XCTAssertEqual(Set(changes.saving.map(\.recordID)), Set((guestRoots + links).map(\.recordID)))
        XCTAssertEqual(stamp["source"] as? Data, originalBytes)
        XCTAssertEqual(root["recap"] as? Data, originalPayload)
        XCTAssertEqual(try cloud.source(from: stamp).nomination, nomination)
        XCTAssertEqual(try cloud.groupSourceID(for: canonical, records: [sibling.recordName: added]), sibling)
        // An existing addressed group continues using its original roster.
        try cloud.encode(next, into: stamp)
        XCTAssertEqual(try cloud.groupSourceID(for: canonical, records: [original.recordName: stamp]), original)
        XCTAssertEqual(try cloud.source(from: stamp).group, group)
    }

    func testInvitationStatusRequiresTheOriginalPrivateParticipant() throws {
        var (_, _, group) = try groupFixture()
        func status(_ guest: InvitationGroup.Guest, share: String = "share-0", participant: String = "guest-0",
                    role: CKShare.ParticipantRole = .privateUser, permission: CKShare.ParticipantPermission = .readOnly,
                    acceptance: CKShare.ParticipantAcceptanceStatus = .accepted) -> InvitationStatus? {
            CloudKitSessionSharing.invitationStatus(for: guest, shareID: CKRecord.ID(recordName: share),
                                                     participantID: participant, role: role, permission: permission,
                                                     acceptance: acceptance)
        }

        XCTAssertNil(status(group.guests[0]), "A suggestion alone does not address a share")
        try bindGuests(&group)
        let guest = group.guests[0]
        XCTAssertEqual(status(guest, acceptance: .pending), .pending)
        XCTAssertEqual(status(guest), .accepted)
        XCTAssertNil(status(guest, share: "share-1"))
        XCTAssertNil(status(guest, participant: "guest-1"))
        XCTAssertNil(status(guest, participant: ""))
        XCTAssertNil(status(guest, role: .owner))
        XCTAssertNil(status(guest, role: .publicUser))
        XCTAssertNil(status(guest, permission: .readWrite))
        XCTAssertNil(status(guest, acceptance: .unknown))
        XCTAssertNil(status(guest, acceptance: .removed))
        let viewer = group.guests[2]
        XCTAssertNil(viewer.suggestion)
        XCTAssertEqual(status(viewer, share: "share-2", participant: "guest-2"), .accepted)
    }

    func testInvitationStatusDoesNotChangeSettingsAndExpiresWithVerification() async throws {
        var (owner, session, group) = try groupFixture()
        try bindGuests(&group)
        let sharing = SessionSharing(journal: owner, containerID: nil)
        let guest = group.guests[0]
        sharing.simulateOwner(session.id, photoCount: 1, group: group, statuses: [guest.id: .pending])
        let pending = try XCTUnwrap(sharing.groups[session.id])
        XCTAssertNil(sharing.candidate(for: session, guestID: guest.id))
        let candidate = OwnerConnection(id: session.id, nomination: try XCTUnwrap(guest.boundNomination),
                                        recipient: CKRecord.ID(recordName: "verified-guest"), state: .available,
                                        guestID: guest.id)
        sharing.simulateOwner(session.id, photoCount: 1, group: group, statuses: [guest.id: .accepted],
                              guestConnections: [guest.id: candidate])
        let accepted = try XCTUnwrap(sharing.groups[session.id])
        XCTAssertNotEqual(pending, accepted)
        XCTAssertEqual(pending.settings, accepted.settings)
        try await sharing.setPhotoSharing(for: session.id, expected: pending, photos: nil)
        XCTAssertNil(sharing.groups[session.id]?.photoCount)
        XCTAssertNotEqual(pending.settings, sharing.groups[session.id]?.settings)
        XCTAssertEqual(sharing.invitationStatuses(for: session.id), [guest.id: .accepted])
        XCTAssertEqual(sharing.candidate(for: session, guestID: guest.id), candidate)
        XCTAssertTrue(sharing.confirmedPlays(calendar: .current).isEmpty)
        await sharing.connectivityChanged(connected: false)
        XCTAssertTrue(sharing.invitationStatuses(for: session.id).isEmpty)
        XCTAssertNil(sharing.candidate(for: session, guestID: guest.id))
        await sharing.connectivityChanged(connected: true)
        XCTAssertTrue(sharing.invitationStatuses(for: session.id).isEmpty)
        sharing.simulateOwner(session.id, photoCount: nil, group: group, statuses: [guest.id: .accepted])
        sharing.accountChanged()
        XCTAssertTrue(sharing.invitationStatuses(for: session.id).isEmpty)
    }

    func testGroupReservationsAndPrivatePayloads() throws {
        var (owner, session, group) = try groupFixture()
        let viewer = group.guests[2]
        let preview = SessionShareDraft(session: session, journal: owner)
        XCTAssertThrowsError(try group.add(" ELM@example.com "))
        XCTAssertThrowsError(try group.add("missing-domain"))
        XCTAssertThrowsError(try group.suggest(session.entries[0], to: viewer, session: session, ownerID: owner.me.id))
        XCTAssertThrowsError(try group.suggest(session.entries[1], to: viewer, session: session, ownerID: owner.me.id))
        XCTAssertNil(group.guests[0].recap(from: preview.recap, session: session).proposal)
        XCTAssertEqual(group.reservation(for: session.entries[1], except: viewer), group.guests[0])
        try bindGuests(&group)
        try group.validate(session: session, ownerID: owner.me.id)
        var stamp = preview.source
        stamp.group = group
        let data = try JSONEncoder().encode(stamp)
        XCTAssertEqual(try JSONDecoder().decode(SessionShareDraft.Source.self, from: data).group, group)
        let zone = CKRecordZone.ID(zoneName: "LedgerSessionShares-test", ownerName: "owner")
        for (index, guest) in group.guests.enumerated() {
            let recap = guest.recap(from: preview.recap, session: session)
            XCTAssertEqual(recap.proposal?.row, index < 2 ? index + 1 : nil)
            let root = CKRecord(recordType: CloudKitSessionSharing.recapType,
                                recordID: CKRecord.ID(recordName: "recap-test-guest-\(guest.id)", zoneID: zone))
            try CloudKitSessionSharing.encode(recap, into: root)
            let bytes = try XCTUnwrap(root["recap"] as? Data)
            let text = String(decoding: bytes, as: UTF8.self)
            for field in ["example.com", "share-", "guest-", session.id.uuidString, session.notes, "binding",
                          session.entries[1].playerID.uuidString, session.entries[1].id.uuidString] {
                XCTAssertFalse(text.contains(field))
            }
            for other in group.guests where other.id != guest.id {
                let foreign = try XCTUnwrap(other.binding?.recipientKey)
                XCTAssertFalse(text.contains(foreign))
                if let suggestion = other.suggestion { XCTAssertFalse(text.contains(suggestion.id.uuidString)) }
                XCTAssertNil(ReceivedSession(id: "wrong", zone: zone, recap: recap, recipientKey: foreign).recap.proposal)
            }
        }
        try group.add("pine@example.com")
        XCTAssertNil(group.guests.last?.suggestion)
        let first = group.guests[0]
        let second = group.guests[1]
        session.entries.swapAt(1, 2)
        group.reconcile(session: session, ownerID: owner.me.id)
        XCTAssertEqual(first.row(in: session), 2)
        XCTAssertEqual(second.row(in: session), 1)
        session.entries[1] = Entry(playerID: session.entries[1].playerID)
        group.reconcile(session: session, ownerID: owner.me.id)
        XCTAssertNil(group.guests[1].suggestion)
        XCTAssertEqual(group.guests[0], first)
        XCTAssertThrowsError(try group.remove(second))
        try group.remove(first)
        XCTAssertNil(group.reservation(for: session.entries[2], except: viewer))
    }

    func testGroupHierarchySavesOnlyChangedRootsAndIndependentPhotoChildren() async throws {
        let (owner, original, roster) = try groupFixture()
        var group = roster
        var session = original
        let cloud = CloudKitSessionSharing(containerID: "synthetic")
        let zone = CKRecordZone.ID(zoneName: "LedgerSessionShares-test", ownerName: CKCurrentUserDefaultName)
        let canonical = CKRecord.ID(recordName: "recap-synthetic", zoneID: zone)
        let roots = group.guests.map {
            CKRecord(recordType: CloudKitSessionSharing.recapType,
                     recordID: CKRecord.ID(recordName: canonical.recordName + "-guest-" + $0.id.uuidString, zoneID: zone))
        }
        let shares = roots.map(CloudKitSessionSharing.makeShare(root:))
        for (index, share) in shares.enumerated() {
            let key = CloudKitSessionSharing.recipientKey(shareID: share.recordID, participantID: "guest-\(index)")
            try group.bind(.init(shareName: share.recordID.recordName, recipientKey: key), to: group.guests[index])
        }
        var records: [String: CKRecord] = [:]
        var additions: [CKRecord] = roots + shares
        var grant: SharedGalleryGrant?
        func changes() async throws -> (saving: [CKRecord], deleting: [CKRecord.ID]) {
            let draft = SessionShareDraft(session: session, journal: owner)
            var stamp = draft.source
            stamp.group = group
            stamp.gallery = grant
            return try await cloud.groupHierarchyChanges(canonical: canonical, stamp: stamp, session: session,
                                                         draft: draft, records: records,
                                                         additions: additions, staging: scratch())
        }
        let initial = try await changes()
        XCTAssertEqual(initial.saving.count, 6)
        XCTAssertTrue(initial.deleting.isEmpty)
        XCTAssertEqual(try roots.map { try CloudKitSessionSharing.recap(from: $0).proposal?.row }, [1, 2, nil])
        for record in initial.saving { records[record.recordID.recordName] = record }
        additions = []
        let unchanged = try await changes()
        XCTAssertTrue(unchanged.saving.isEmpty)
        XCTAssertTrue(unchanged.deleting.isEmpty)
        let before = try roots.map(CloudKitSessionSharing.recap(from:))
        let rowIDs = try before.flatMap { try XCTUnwrap($0.rowIDs) }
        XCTAssertEqual(Set(rowIDs).count, roots.count * session.entries.count,
                       "Each guest share must have its own set of linkable row IDs")
        try group.suggest(session.entries[3], to: group.guests[1], session: session, ownerID: owner.me.id)
        let corrected = try await changes()
        XCTAssertEqual(corrected.saving.map(\.recordID), [roots[1].recordID])
        XCTAssertEqual(try CloudKitSessionSharing.recap(from: roots[0]), before[0])
        XCTAssertNotEqual(try CloudKitSessionSharing.recap(from: roots[1]).proposal?.id, before[1].proposal?.id)
        XCTAssertEqual(try CloudKitSessionSharing.recap(from: roots[2]), before[2])

        let (_, _, withPhoto) = try fixture()
        session.photos = withPhoto.photos
        grant = SharedGalleryGrant(shareName: "synthetic-source", snapshot: .init(session: session, journal: owner))
        let enabled = try await changes()
        let children = enabled.saving.filter { $0.recordType == SharedPhotoAsset.recordType }
        XCTAssertEqual(children.count, roots.count)
        XCTAssertEqual(Set(children.compactMap { $0.parent?.recordID }), Set(roots.map(\.recordID)))
        for child in children { records[child.recordID.recordName] = child }
        grant = nil
        let disabled = try await changes()
        XCTAssertEqual(Set(disabled.deleting), Set(children.map(\.recordID)))
        XCTAssertEqual(Set(disabled.saving.map(\.recordID)), Set(roots.map(\.recordID)))
    }

    func testGroupIdentitySurvivesRedeliveryButNotAnAccountOrSessionChange() {
        func id(root: String, share: String, owner: String = "a", viewer: String = "b") -> String {
            let zone = CKRecordZone.ID(zoneName: "LedgerSessionShares-test", ownerName: owner)
            return CloudKitSessionSharing.receivedID(root: CKRecord.ID(recordName: root, zoneID: zone),
                                                    share: CKRecord.ID(recordName: share, zoneID: zone),
                                                    containerID: "synthetic", account: CKRecord.ID(recordName: viewer))
        }
        let initial = id(root: "recap-one-guest-first", share: "first")
        XCTAssertEqual(initial, id(root: "recap-one-guest-next", share: "second"))
        XCTAssertNotEqual(initial, id(root: "recap-two-guest-first", share: "first"))
        XCTAssertNotEqual(initial, id(root: "recap-one-guest-first", share: "first", viewer: "c"))
        XCTAssertNotEqual(initial, id(root: "recap-one-guest-first", share: "first", owner: "d"))
        XCTAssertNotEqual(id(root: "recap-one", share: "first"), id(root: "recap-one", share: "second"))
    }

    func testGroupAcceptanceOrderCorrectionsAndRevocation() async throws {
        var (owner, session, group) = try groupFixture()
        try bindGuests(&group)
        let directory = try scratch()
        let calendar = Calendar.current
        let zone = CKRecordZone.ID(zoneName: "LedgerSessionShares-test", ownerName: "owner")
        let viewer = JournalStore(url: directory.appending(path: "independent.json"))
        let own = GameSession(game: session.game, date: session.date, entries: [Entry(playerID: viewer.me.id)])
        try viewer.save(own, players: [])
        let choices = SyntheticParticipationStore()
        func device(_ id: String) -> SessionSharing {
            SessionSharing(journal: viewer, containerID: nil, removalsURL: directory.appending(path: id), choiceStore: choices)
        }
        func receive(_ index: Int) throws -> ReceivedSession {
            let guest = group.guests[index]
            let binding = try XCTUnwrap(guest.binding)
            let root = CKRecord.ID(recordName: "recap-test-guest-\(guest.id)", zoneID: zone)
            let share = CKRecord.ID(recordName: binding.shareName, zoneID: zone)
            let account = CKRecord.ID(recordName: "account-\(index)")
            let id = CloudKitSessionSharing.receivedID(root: root, share: share, containerID: "test", account: account)
            let recap = guest.recap(from: SessionShareDraft(session: session, journal: owner).recap, session: session)
            return ReceivedSession(id: id, zone: zone, recap: recap, recipientKey: binding.recipientKey, rootID: root)
        }
        let first = device("first")
        let second = device("second")
        let otherDevice = device("second-again")
        let unmapped = device("unmapped")
        let a = try receive(0)
        let b = try receive(1)
        let c = try receive(2)
        XCTAssertNotEqual(a.id, b.id)
        _ = try await second.accept(.fixture(b))
        _ = try await unmapped.accept(.fixture(c))
        _ = try await first.accept(.fixture(a))
        XCTAssertNil(unmapped.participation(for: c, calendar: calendar))
        XCTAssertTrue(choices.saved.isEmpty)
        for (device, invitation) in [(first, a), (second, b)] {
            XCTAssertTrue(device.confirmedPlays(calendar: calendar).isEmpty)
            let pending = try XCTUnwrap(device.participation(for: invitation, calendar: calendar))
            XCTAssertEqual(pending.matches.count, 1)
            try await device.decide(pending, include: true, calendar: calendar)
        }
        _ = try await second.accept(.fixture(b))
        _ = try await otherDevice.accept(.fixture(b))
        otherDevice.simulateRefresh([b, b])
        XCTAssertEqual(choices.saved.count, 2)
        XCTAssertEqual(first.confirmedPlays(calendar: calendar).map(\.outcome), [.wins])
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).map(\.outcome), [.losses])
        XCTAssertEqual(otherDevice.confirmedPlays(calendar: calendar).count, 1)

        var draft = InvitationDraft()
        try draft.viewers.add("later@example.com")
        let previous = OwnedSessionShare(id: CKRecord.ID(recordName: "roster"), photoCount: nil, group: group)
        group = try draft.review(session: session, journal: owner, existing: previous,
                                 connections: [:], includePhotos: false).group
        try group.bind(.init(shareName: "extra", recipientKey: "extra-recipient"), to: group.guests[3])
        XCTAssertEqual(try receive(0), a)
        XCTAssertEqual(try receive(1), b)
        first.simulateRefresh([try receive(0)])
        second.simulateRefresh([try receive(1)])
        XCTAssertEqual(first.confirmedPlays(calendar: calendar).count, 1)
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).count, 1)
        XCTAssertEqual(choices.saved.count, 2)

        let stale = try XCTUnwrap(second.participation(for: b, calendar: calendar))
        try group.suggest(session.entries[3], to: group.guests[1], session: session, ownerID: owner.me.id)
        let updated = try receive(1)
        XCTAssertNotEqual(updated.recap.proposal?.id, b.recap.proposal?.id)
        XCTAssertEqual(try receive(0), a)
        XCTAssertEqual(try receive(2), c)
        second.simulateRefresh([updated])
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        do {
            try await second.decide(stale, include: true, calendar: calendar)
            XCTFail("Cannot confirm a superseded suggestion")
        } catch JournalCloudError.conflict {}
        let pending = try XCTUnwrap(second.participation(for: updated, calendar: calendar))
        XCTAssertNil(pending.player.score)
        try await second.decide(pending, include: false, calendar: calendar)
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        let declined = try XCTUnwrap(second.participation(for: updated, calendar: calendar))
        try await second.decide(declined, include: true, calendar: calendar)
        session.entries[3].isWinner = true
        session.entries.swapAt(2, 3)
        second.simulateRefresh([try receive(1)])
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).map(\.outcome), [.wins])
        try group.suggest(nil, to: group.guests[1], session: session, ownerID: owner.me.id)
        second.simulateRefresh([try receive(1)])
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        XCTAssertEqual(second.received.count, 1)
        try group.remove(group.guests[1])
        second.simulateRefresh([])
        XCTAssertTrue(second.received.isEmpty)
        first.simulateRefresh([try receive(0)])
        XCTAssertEqual(first.confirmedPlays(calendar: calendar).count, 1)
        XCTAssertEqual(viewer.data.sessions, [own])
    }

    func testProposedRowIsPrivateAndBoundToOneRecipient() throws {
        let (owner, alex, session) = try fixture()
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: session.entries[1].id, playerID: alex.id)
        let preview = SessionShareDraft(session: session, journal: owner, nomination: nomination)
        XCTAssertNil(preview.recap.proposal)
        let share = CKRecord.ID(recordName: "synthetic-share")
        let first = CloudKitSessionSharing.recipientKey(shareID: share, participantID: "synthetic-a")
        let other = CloudKitSessionSharing.recipientKey(shareID: share, participantID: "synthetic-b")
        XCTAssertNotEqual(first, other)
        XCTAssertNotEqual(first, CloudKitSessionSharing.recipientKey(shareID: CKRecord.ID(recordName: "another"),
                                                                     participantID: "synthetic-a"))
        XCTAssertNil(nomination.bound(to: []))
        XCTAssertNil(nomination.bound(to: [first, other]))
        let bound = try XCTUnwrap(nomination.bound(to: [first]))
        XCTAssertEqual(bound.bound(to: [first, other]), bound)
        XCTAssertNil(bound.bound(to: [other]))
        let draft = SessionShareDraft(session: session, journal: owner, nomination: bound)
        XCTAssertTrue(draft.source.isNewer(than: preview.source))
        XCTAssertEqual(draft.recap.proposal?.row, 1)
        let target = ReceivedSession(id: "a", zone: share.zoneID, recap: draft.recap, recipientKey: first)
        let viewer = ReceivedSession(id: "b", zone: share.zoneID, recap: draft.recap, recipientKey: other)
        XCTAssertNotNil(target.recap.proposal)
        XCTAssertNil(viewer.recap.proposal)
        XCTAssertEqual(viewer.recap.players, target.recap.players)
        let data = try JSONEncoder().encode(draft.recap)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let proposal = try XCTUnwrap(json["proposal"] as? [String: Any])
        XCTAssertEqual(Set(proposal.keys), ["row", "id", "recipient"])
        let text = String(decoding: data, as: UTF8.self)
        for field in [session.id.uuidString, session.entries[1].id.uuidString, alex.id.uuidString, "synthetic-a", session.notes] {
            XCTAssertFalse(text.contains(field))
        }

        let record = CKRecord(recordType: "LedgerSharedParticipation")
        let choice = ParticipationChoice(proposalID: bound.id, included: true, reviewedMatches: [])
        record["choice"] = try JSONEncoder().encode(choice)
        XCTAssertEqual(try CloudKitSessionSharing.choice(from: record), choice)
        record.setParent(CKRecord.ID(recordName: "unexpected"))
        XCTAssertThrowsError(try CloudKitSessionSharing.choice(from: record))
    }

    func testRowTokensFollowOnlyTheSameEntryInTheSameShare() throws {
        let (owner, alex, original) = try fixture()
        let share = CKRecord.ID(recordName: "first")
        let draft = SessionShareDraft(session: original, journal: owner)
        let recap = draft.recap(for: share)
        let tokens = try XCTUnwrap(recap.rowIDs)
        XCTAssertEqual(Set(tokens).count, original.entries.count)
        XCTAssertTrue(Set(tokens).isDisjoint(with: try XCTUnwrap(draft.recap(for: .init(recordName: "second")).rowIDs)))
        let root = CKRecord(recordType: CloudKitSessionSharing.recapType, recordID: .init(recordName: "recap-synthetic",
            zoneID: .init(zoneName: CloudKitSessionSharing.zonePrefix + "test", ownerName: CKCurrentUserDefaultName)))
        try CloudKitSessionSharing.encode(recap, into: root)
        XCTAssertEqual(try CloudKitSessionSharing.recap(from: root), recap)
        let payload = try XCTUnwrap(root["recap"] as? Data)
        let text = String(decoding: payload, as: UTF8.self)
        for entry in original.entries {
            XCTAssertFalse(text.contains(entry.id.uuidString))
            XCTAssertFalse(text.contains(entry.playerID.uuidString))
        }

        var edited = original
        edited.entries.swapAt(0, 2)
        edited.entries[1].score = "75"
        let reordered = SessionShareDraft(session: edited, journal: owner).recap(for: share)
        XCTAssertEqual(reordered.rowIDs, [tokens[2], tokens[1], tokens[0]])
        edited.entries[0].playerID = alex.id
        edited.entries[1] = Entry(playerID: alex.id)
        let replacement = try XCTUnwrap(SessionShareDraft(session: edited, journal: owner).recap(for: share).rowIDs)
        XCTAssertNotEqual(replacement[0], tokens[2])
        XCTAssertNotEqual(replacement[1], tokens[1])
        let otherDevice = JournalStore(url: try scratch().appending(path: "owner.json"))
        edited.entries[2].playerID = otherDevice.me.id
        XCTAssertEqual(SessionShareDraft(session: edited, journal: otherDevice).recap(for: share).rowIDs, replacement)
    }

    func testPrivateLinkRecordRoundTripKeepsRecapDataOutOfJournalSync() throws {
        let (owner, _, session) = try fixture()
        let id = CKRecord.ID(recordName: "invitation")
        let recap = SessionShareDraft(session: session, journal: owner).recap(for: id)
        let root = try scratch()
        let viewer = JournalStore(url: root.appending(path: "recipient.json"))
        let links = SharedPlayerLinks(id: "synthetic-recipient", recap: recap, journal: viewer.data)
        let key = try XCTUnwrap(links.keys[0])
        let recordID = JournalRecordKey.playerLink(key)
        let record = CKRecord(recordType: "LedgerRecord", recordID: CKRecord.ID(recordName: recordID.name))
        let staging = root.appending(path: "link.json")
        for action in [SharedPlayerSelection.create("Private player"), .remove] {
            try viewer.savePlayerLink(action, for: key)
            let change = try XCTUnwrap(viewer.change(for: recordID))
            try CloudKitJournal.encode(change, in: record, staging: staging)
            XCTAssertEqual(try CloudKitJournal.change(from: record, key: recordID), change)
            let payload = try String(contentsOf: staging, encoding: .utf8)
            for field in [session.game, session.notes, "Private player", "synthetic-recipient"] + (recap.rowIDs ?? []) {
                XCTAssertFalse(payload.contains(field))
            }
            XCTAssertNil(record.share)
            XCTAssertNil(record.parent)
        }
    }

    func testSharedPlayerLinksFollowParticipationEditsAndAccess() async throws {
        let directory = try scratch()
        let (owner, guest, original) = try fixture()
        var session = original
        let extra = Player(name: owner.me.name)
        session.entries.append(Entry(playerID: extra.id, score: "13"))
        try owner.save(session, players: [extra])
        let savedOwner = owner.data.sessions
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: session.entries[1].id,
                                                       playerID: guest.id, recipient: "synthetic-viewer")
        let share = CKRecord.ID(recordName: "invitation")
        func receive(_ session: GameSession, as id: String = "viewer-share") -> ReceivedSession {
            let draft = SessionShareDraft(session: session, journal: owner, nomination: nomination)
            return ReceivedSession(id: id, zone: share.zoneID, recap: draft.recap(for: share),
                                   recipientKey: id == "viewer-share" ? nomination.recipient : nil)
        }
        let calendar = Calendar.current
        let choices = SyntheticParticipationStore()
        let file = directory.appending(path: "viewer.json")
        let viewer = JournalStore(url: file)
        let first = Player(name: "Rowan")
        let second = Player(name: "Rowan")
        let local = GameSession(game: "Private game", date: original.date,
                                entries: [Entry(playerID: viewer.me.id), Entry(playerID: second.id)])
        try viewer.save(local, players: [first, second])
        let sharing = SessionSharing(journal: viewer, containerID: nil, removalsURL: directory.appending(path: "hidden"),
                                     choiceStore: choices)
        let initial = receive(session)
        let id = try await sharing.accept(.fixture(initial))
        func highlight() -> MeProfileStats.Highlight {
            MeProfileStats(journal: viewer.data, playerID: viewer.me.id, calendar: calendar, today: .now,
                           shared: sharing.confirmedPlays(calendar: calendar)).mostPlayedWith
        }
        XCTAssertEqual(initial.recap.players[0].displayName, initial.recap.players[3].displayName)
        XCTAssertTrue(sharing.playerLinks(for: initial).players.isEmpty)
        XCTAssertThrowsError(try sharing.saveLink(.existing(viewer.me), row: 0, in: initial, replacing: nil))
        XCTAssertThrowsError(try sharing.saveLink(.create("Self"), row: 1, in: initial, replacing: nil))
        XCTAssertThrowsError(try sharing.saveLink(.create("  "), row: 2, in: initial, replacing: nil))
        try sharing.saveLink(.existing(second), row: 0, in: initial, replacing: nil)
        XCTAssertThrowsError(try sharing.saveLink(.existing(second), row: 3, in: initial, replacing: nil))
        try sharing.saveLink(.create("  River "), row: 3, in: initial, replacing: nil)
        let created = try XCTUnwrap(viewer.data.players.last)
        XCTAssertEqual(created.name, "River")
        XCTAssertEqual(sharing.playerLinks(for: initial).players, [0: second.id, 3: created.id])
        XCTAssertEqual(sharing.received, [initial])
        XCTAssertEqual(viewer.data.sessions, [local])
        XCTAssertEqual(highlight().count, 1)
        let pending = try XCTUnwrap(sharing.participation(for: initial, calendar: calendar))
        try await sharing.decide(pending, include: true, calendar: calendar)
        _ = try await sharing.accept(.fixture(initial))
        sharing.simulateRefresh([initial, initial])
        XCTAssertEqual(highlight().names, ["Rowan (2)"])
        XCTAssertEqual(highlight().count, 2)
        XCTAssertEqual(highlight().sharedCount, 1)
        XCTAssertEqual(sharing.confirmedPlays(calendar: calendar).first?.companionIDs, [second.id, created.id])

        let restored = JournalStore(url: file)
        XCTAssertEqual(restored.data.sharedPlayerLinks, viewer.data.sharedPlayerLinks)
        let cloud = SyntheticJournalCloud()
        let sync = JournalSync(store: restored, cloud: cloud)
        try await sync.turnOn(expectedAccount: nil)
        await sync.refresh()
        let secondDevice = JournalStore(url: directory.appending(path: "second.json"))
        let secondSync = JournalSync(store: secondDevice, cloud: cloud)
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()
        await secondSync.refresh()
        XCTAssertEqual(secondSync.status, .upToDate)
        XCTAssertNotEqual(secondDevice.me.id, viewer.me.id)
        let other = SessionSharing(journal: secondDevice, containerID: nil, choiceStore: choices)
        _ = try await other.accept(.fixture(initial))
        XCTAssertEqual(other.confirmedPlays(calendar: calendar), sharing.confirmedPlays(calendar: calendar))
        let viewOnly = receive(session, as: "other-viewer-share")
        _ = try await other.accept(.fixture(viewOnly))
        XCTAssertTrue(other.playerLinks(for: viewOnly).players.isEmpty)
        try other.saveLink(.existing(first), row: 0, in: viewOnly, replacing: nil)
        XCTAssertEqual(other.confirmedPlays(calendar: calendar).count, 1)
        XCTAssertEqual(other.playerLinks(for: initial).players[0], second.id)
        other.accountChanged()
        XCTAssertTrue(other.confirmedPlays(calendar: calendar).isEmpty)

        try sharing.saveLink(.existing(first), row: 0, in: initial, replacing: second.id)
        XCTAssertEqual(highlight().count, 1)
        XCTAssertThrowsError(try sharing.saveLink(.remove, row: 0, in: initial, replacing: second.id))
        try sharing.saveLink(.remove, row: 3, in: initial, replacing: created.id)
        XCTAssertEqual(sharing.confirmedPlays(calendar: calendar).first?.companionIDs, [first.id])
        try sharing.saveLink(.existing(second), row: 0, in: initial, replacing: first.id)
        session.entries.swapAt(0, 3)
        session.entries[3].score = "91"
        let corrected = receive(session)
        sharing.simulateRefresh([corrected])
        XCTAssertEqual(sharing.playerLinks(for: corrected).players, [3: second.id])
        XCTAssertEqual(highlight().count, 2)
        XCTAssertThrowsError(try sharing.saveLink(.create("Stale"), row: 2, in: initial, replacing: nil))
        session.entries.removeLast()
        sharing.simulateRefresh([receive(session)])
        XCTAssertEqual(highlight().count, 1)
        sharing.simulateRefresh([initial])
        XCTAssertEqual(highlight().count, 2)
        let duplicate = GameSession(game: original.game, date: original.date, entries: [Entry(playerID: viewer.me.id)])
        try viewer.save(duplicate, players: [])
        XCTAssertEqual(highlight().count, 1)
        let review = try XCTUnwrap(sharing.participation(for: initial, calendar: calendar))
        try await sharing.decide(review, include: true, calendar: calendar)
        XCTAssertEqual(highlight().count, 2)
        sharing.simulateRefresh([])
        XCTAssertEqual(highlight().count, 1)
        _ = try await sharing.accept(.fixture(initial))
        XCTAssertEqual(highlight().count, 2)
        try await sharing.removeFromView(id)
        XCTAssertEqual(highlight().count, 1)
        _ = try await sharing.accept(.fixture(initial))
        XCTAssertTrue(sharing.confirmedPlays(calendar: calendar).isEmpty)
        XCTAssertEqual(viewer.data.sessions, [local, duplicate])
        XCTAssertEqual(viewer.data.players, [viewer.me, first, second, created])
        XCTAssertEqual(owner.data.sessions, savedOwner)
    }

    func testSharedParticipationAcrossDevicesCorrectionsAndRemoval() async throws {
        let directory = try scratch()
        let (owner, alex, original) = try fixture()
        let selection = SessionShareDraft.Nomination(id: UUID(), entryID: original.entries[1].id,
                                                      playerID: alex.id, recipient: "synthetic-viewer")
        let calendar = Calendar.current
        let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
        let choices = SyntheticParticipationStore()
        let localFile = directory.appending(path: "viewer.json")
        let viewer = JournalStore(url: localFile)
        let local = GameSession(game: original.game, date: original.date, entries: [Entry(playerID: viewer.me.id)])
        try viewer.save(local, players: [])
        let saved = try Data(contentsOf: localFile)
        func device(_ name: String) -> SessionSharing {
            SessionSharing(journal: viewer, containerID: nil, removalsURL: directory.appending(path: name), choiceStore: choices)
        }
        func receive(_ session: GameSession) -> ReceivedSession {
            let draft = SessionShareDraft(session: session, journal: owner, nomination: selection)
            return ReceivedSession(id: "one-play", zone: zone, recap: draft.recap, recipientKey: selection.recipient)
        }
        let first = device("a")
        let second = device("b")
        let initial = receive(original)
        let id = try await first.accept(.fixture(initial))
        XCTAssertTrue(first.confirmedPlays(calendar: calendar).isEmpty)
        let pending = try XCTUnwrap(first.participation(for: initial, calendar: calendar))
        XCTAssertEqual(pending.matches.count, 1)
        try await first.decide(pending, include: false, calendar: calendar)
        _ = try await first.accept(.fixture(initial))
        XCTAssertEqual(first.received.count, 1)
        XCTAssertTrue(first.confirmedPlays(calendar: calendar).isEmpty)
        let declined = try XCTUnwrap(first.participation(for: initial, calendar: calendar))
        try await first.decide(declined, include: true, calendar: calendar)
        _ = try await second.accept(.fixture(initial))
        _ = try await second.accept(.fixture(initial))
        second.simulateRefresh([initial, initial])
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).map(\.outcome), [.wins])
        XCTAssertEqual(choices.saved.count, 1)
        XCTAssertTrue(second.confirmedPlays(calendar: calendar, in: Date.now..<Date.distantFuture).isEmpty)

        var correction = original
        correction.entries[1].score = "24"
        correction.entries[1].isWinner = false
        correction.entries.swapAt(1, 2)
        let loss = receive(correction)
        second.simulateRefresh([loss])
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).map(\.outcome), [.losses])
        XCTAssertEqual(second.participation(for: loss, calendar: calendar)?.player.score, "24")
        correction.entries[0].isWinner = false
        second.simulateRefresh([receive(correction)])
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).map(\.outcome), [nil])
        correction.entries[2] = Entry(playerID: alex.id)
        second.simulateRefresh([receive(correction)])
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        XCTAssertNil(second.received.first?.recap.proposal)

        try await first.removeFromView(id)
        XCTAssertTrue(first.received.isEmpty)
        XCTAssertTrue(first.confirmedPlays(calendar: calendar).isEmpty)
        _ = try await second.accept(.fixture(initial))
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        let reopened = try XCTUnwrap(second.participation(for: initial, calendar: calendar))
        choices.offline = true
        do {
            try await second.decide(reopened, include: true, calendar: calendar)
            XCTFail("Failed saves must leave participation unchanged")
        } catch JournalCloudError.offline { }
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        choices.offline = false
        try await second.decide(reopened, include: true, calendar: calendar)
        XCTAssertEqual(second.confirmedPlays(calendar: calendar).count, 1)
        second.simulateRefresh([])
        XCTAssertTrue(second.confirmedPlays(calendar: calendar).isEmpty)
        XCTAssertEqual(viewer.data.sessions, [local])
        XCTAssertEqual(viewer.data.players.count, 1)
        XCTAssertEqual(try Data(contentsOf: localFile), saved)
    }

    func testReceivedSessionLifecycleKeepsJournalAndStatsUnchanged() async throws {
        let directory = try scratch()
        let file = directory.appending(path: "viewer.json")
        let (store, _, _) = try fixture(journalURL: file)
        let saved = try Data(contentsOf: file)
        let revision = store.localRevision
        let original = store.data
        let calendar = Calendar.current
        let now = Date()
        let removals = directory.appending(path: "removals.json")
        let sharing = SessionSharing(journal: store, containerID: nil, removalsURL: removals)
        let zone = CKRecordZone.ID(zoneName: "synthetic-zone", ownerName: "synthetic-owner")
        func received(_ title: String, daysAgo: Int, score: String) -> ReceivedSession {
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
            let owner = GameSession(game: title, date: date,
                                    entries: [Entry(playerID: UUID(), score: score, isWinner: true)])
            let recap = SharedSessionRecap(session: owner, playerName: { _ in store.me.name })
            return ReceivedSession(id: "stable-share", zone: zone, recap: recap)
        }
        func rows() -> [SessionListItem] {
            SessionFilters().listItems(in: store.data, shared: sharing.visibleRecaps, calendar: calendar)
        }
        func checkViewer() throws {
            XCTAssertEqual(try Data(contentsOf: file), saved)
            XCTAssertEqual(store.localRevision, revision)
            XCTAssertEqual(store.data.players, original.players)
            XCTAssertEqual(store.data.sessions, original.sessions)
            let stats = PlayerStats.calculate(store.me.id, sessions: store.data.sessions)
            XCTAssertEqual([stats.played, stats.decided, stats.wins], [3, 2, 1])
            XCTAssertEqual(stats.rate, "50%")
            let recent = HistorySummary(playerID: store.me.id, sessions: store.data.sessions, now: now, calendar: calendar)
            XCTAssertEqual(recent.stats.played, 2)
            XCTAssertEqual(recent.companionCount, 1)
            let profile = MeProfileStats(journal: store.data, playerID: store.me.id, calendar: calendar, today: now)
            XCTAssertEqual(profile.weeks.reduce(0) { $0 + $1.count }, 2)
            XCTAssertEqual(profile.mostPlayedWith.count, 3)
            XCTAssertEqual(profile.mostPlayedGame.count, 1)
            XCTAssertEqual(GameTitleGroup.all(in: store.data.sessions, playerID: store.me.id).count, 3)
        }

        let initial = received("Lantern Grove", daysAgo: 1, score: "58")
        let id = try await sharing.accept(.fixture(initial))
        XCTAssertEqual(id, initial.id)
        XCTAssertEqual(rows().count, 4)
        XCTAssertEqual(rows()[2].route, .sharedSession(id))
        try checkViewer()

        let edited = received("New Grove", daysAgo: -1, score: "64")
        sharing.simulateRefresh([edited])
        XCTAssertEqual(rows().first?.route, .sharedSession(id))
        XCTAssertEqual(rows().first?.game, edited.recap.game)
        XCTAssertEqual(sharing.received.first?.recap.players.first?.score, "64")
        XCTAssertFalse(rows().contains { $0.game == initial.recap.game })
        try await sharing.removeFromView(id)
        sharing.simulateRefresh([edited])
        XCTAssertTrue(sharing.receivedIDs.isEmpty)
        XCTAssertEqual(rows().count, original.sessions.count)
        _ = try await sharing.accept(.fixture(edited))
        XCTAssertEqual(sharing.received, [edited])
        sharing.simulateRefresh([])
        XCTAssertFalse(sharing.receivedIDs.contains(id))
        XCTAssertFalse(rows().contains { $0.route == .sharedSession(id) })
        try checkViewer()
    }
    #endif

    func testSharedRecapTracksProfileRenameWithoutEditingSession() throws {
        let (store, _, session) = try fixture()
        let initial = SessionShareDraft(session: session, journal: store)
        let original = try JSONDecoder().decode(SessionShareDraft.Source.self, from: JSONEncoder().encode(initial.source))
        XCTAssertFalse(initial.source.isNewer(than: original))
        try store.renameMe("Rowan Vale")
        let renamed = SessionShareDraft(session: session, journal: store, keepingDay: initial.recap.day)
        XCTAssertEqual(renamed.source.version, initial.source.version)
        XCTAssertEqual(renamed.recap.players[0].displayName, "Rowan Vale")
        XCTAssertTrue(renamed.source.isNewer(than: original))
        XCTAssertFalse(original.isNewer(than: renamed.source))

        let saved = try JSONDecoder().decode(SessionShareDraft.Source.self, from: JSONEncoder().encode(renamed.source))
        XCTAssertFalse(renamed.source.isNewer(than: saved))
        try store.renameMe("River Vale")
        let latest = SessionShareDraft(session: session, journal: store)
        XCTAssertTrue(latest.source.isNewer(than: saved))
        XCTAssertFalse(saved.isNewer(than: latest.source))
    }

    func testSharedRecapTracksOnlyParticipatingPlayersAndReadsLegacySources() throws {
        let (store, alex, _) = try fixture()
        try store.enableSync(account: "synthetic")
        let session = GameSession(game: "Synthetic solo", entries: [Entry(playerID: alex.id)])
        try store.save(session, players: [])
        let original = SessionShareDraft(session: session, journal: store)
        try store.renameMe("Rowan Vale")
        let unrelated = SessionShareDraft(session: session, journal: store)
        XCTAssertFalse(unrelated.source.isNewer(than: original.source))

        var renamed = alex
        renamed.name = "Alex Vale"
        let key = JournalRecordKey.player(alex.id)
        try store.merge([JournalChange(key: key, version: .next(after: store.version(for: key)), value: .player(renamed))])
        let updated = SessionShareDraft(session: session, journal: store)
        XCTAssertEqual(updated.recap.players.first?.displayName, renamed.name)
        XCTAssertTrue(updated.source.isNewer(than: original.source))
        XCTAssertFalse(original.source.isNewer(than: updated.source))

        struct LegacySource: Encodable {
            let version: JournalVersion?
            let date: Date
        }
        let legacy = try JSONEncoder().encode(LegacySource(version: original.source.version, date: session.date))
        let previous = try JSONDecoder().decode(SessionShareDraft.Source.self, from: legacy)
        XCTAssertTrue(updated.source.isNewer(than: previous))
        XCTAssertFalse(previous.isNewer(than: updated.source))
    }

    func testSharedRecapWaitsForConcurrentNameAndScoreEditsToConverge() throws {
        let (owner, _, session) = try fixture()
        let url = try scratch().appendingPathComponent("second-journal.json")
        try JSONEncoder().encode(owner.data).write(to: url)
        let second = JournalStore(url: url)
        try second.enableSync(account: "synthetic")

        try owner.renameMe("Rowan Vale")
        let renamed = SessionShareDraft(session: session, journal: owner)
        var edited = session
        edited.entries[0].score = "96"
        try second.save(edited, players: [])
        let rescored = SessionShareDraft(session: edited, journal: second)
        XCTAssertFalse(renamed.source.isNewer(than: rescored.source))
        XCTAssertFalse(rescored.source.isNewer(than: renamed.source))

        try second.merge([XCTUnwrap(owner.change(for: .profile))])
        let combined = SessionShareDraft(session: edited, journal: second)
        XCTAssertTrue(combined.source.isNewer(than: rescored.source))
        XCTAssertTrue(combined.source.isNewer(than: renamed.source))
        XCTAssertEqual(combined.recap.players[0].displayName, "Rowan Vale")
        XCTAssertEqual(combined.recap.players[0].score, "96")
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

    func testPlayersListReflectsConnectionRefresh() throws {
        let (store, player, session) = try fixture()
        let sharing = SessionSharing(journal: store, containerID: nil)
        let nomination = SessionShareDraft.Nomination(id: UUID(), entryID: session.entries[1].id,
                                                      playerID: player.id, recipient: "bound")
        func refresh(_ state: OwnerConnection.State?) {
            let link = state.map {
                OwnerConnection(id: session.id, nomination: nomination,
                                recipient: CKRecord.ID(recordName: "synthetic-guest"), state: $0)
            }
            sharing.simulateOwner(session.id, photoCount: nil, connection: link)
        }

        try withHostedWindow(PlayersView().environment(store).environment(sharing)) { window in
            let neutral = try snapshot(window)
            refresh(.pending)
            XCTAssertEqual(try snapshot(window), neutral)
            refresh(.connected)
            XCTAssertNotEqual(try snapshot(window), neutral)
            refresh(nil)
            XCTAssertEqual(try snapshot(window), neutral)
        }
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

    func testSessionListsRenderCoverAfterSyncAndReopen() async throws {
        let root = try scratch()
        let source = JournalStore(url: root.appendingPathComponent("source.json"))
        let destination = root.appendingPathComponent("destination.json")
        let receiver = JournalStore(url: destination)
        let cloud = SyntheticJournalCloud()
        let upload = JournalSync(store: source, cloud: cloud)
        let download = JournalSync(store: receiver, cloud: cloud)
        var session = GameSession(game: "Synthetic covers", entries: [Entry(playerID: source.me.id)])
        for color in [UIColor.orange, UIColor.blue] {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            }
            try session.appendPhoto(image)
        }
        try source.save(session, players: [])
        try await upload.turnOn(expectedAccount: nil)
        try await download.turnOn(expectedAccount: nil)
        await upload.refresh()
        await download.refresh()
        let history = try render(HistoryView(path: .constant([]), openMe: {}).environment(receiver))
        let all = try render(NavigationStack { AllSessionsView() }.environment(receiver))
        let player = try render(NavigationStack { PlayerDetail(player: receiver.me) }.environment(receiver))

        session.coverPhotoID = session.photos[1].id
        try source.save(session, players: [])
        await upload.refresh()
        await download.refresh()
        let reopened = JournalStore(url: destination)
        XCTAssertEqual(reopened.data.sessions.first?.photos, session.photos)
        XCTAssertEqual(reopened.data.sessions.first?.primaryPhoto, session.photos[1].data)
        XCTAssertNotEqual(history, try render(HistoryView(path: .constant([]), openMe: {}).environment(reopened)))
        XCTAssertNotEqual(all, try render(NavigationStack { AllSessionsView() }.environment(reopened)))
        XCTAssertNotEqual(player, try render(NavigationStack { PlayerDetail(player: reopened.me) }.environment(reopened)))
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

    func testPrivacyPolicyLinkUsesThePublicPolicy() {
        XCTAssertEqual(PrivacyPolicyLink.destination.absoluteString, "https://tabletop-ledger.github.io/tabletop-ledger/privacy/")
    }

    func testAnalyticsPromptWrapsAtNarrowAccessibilityWidth() {
        let prompt = AnalyticsConsentPrompt {}.dynamicTypeSize(.accessibility5)
        let host = UIHostingController(rootView: prompt)

        let wide = host.sizeThatFits(in: CGSize(width: 430, height: 2000))
        let narrow = host.sizeThatFits(in: CGSize(width: 318, height: 2000))

        XCTAssertEqual(narrow.width, 318, accuracy: 1)
        XCTAssertGreaterThan(narrow.height, wide.height)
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
        unrecorded.photos = []
        unrecorded.notes = ""
        unrecorded.rating = 0
        unrecorded.entries = unrecorded.entries.map { var entry = $0; entry.isWinner = false; return entry }
        try store.save(unrecorded, players: [])
        XCTAssertNotEqual(detail, try render(NavigationStack {
            SessionDetail(sessionID: session.id)
        }.environment(store)))
    }

    #if DEBUG && targetEnvironment(simulator)
    func testPostHogSDKEventMappingKeepsTheProductionEventNames() {
        let saved = ProductEvent.sessionCreated(source: .playAgain, scoreMode: .breakdown,
                                                gameName: .playAgain, catalogLinked: true).sdkCapture
        XCTAssertEqual(saved.name, "session_created")
        XCTAssertEqual(Set(saved.properties.keys), ["source", "score_mode", "game_name_source", "catalog_linked"])
        XCTAssertEqual(saved.properties["game_name_source"] as? String, "play_again")
        XCTAssertEqual(saved.properties["catalog_linked"] as? Bool, true)
        XCTAssertEqual(saved.properties["source"] as? String, "play_again")
        XCTAssertEqual(saved.properties["score_mode"] as? String, "breakdown")
        let replay = ProductEvent.playAgainUsed.sdkCapture
        XCTAssertEqual(replay.name, "play_again_used")
        XCTAssertTrue(replay.properties.isEmpty)
        for source in [SessionCreationSource.manual, .playAgain] {
            let discard = ProductEvent.sessionEditorDiscarded(source: source).sdkCapture
            XCTAssertEqual(discard.name, "session_editor_discarded")
            XCTAssertEqual(Set(discard.properties.keys), ["source"])
            XCTAssertEqual(discard.properties["source"] as? String, source.rawValue)
        }
        let share = ProductEvent.recapShareCompleted.sdkCapture
        XCTAssertEqual(share.name, "recap_share_completed")
        XCTAssertTrue(share.properties.isEmpty)
    }

    func testRecapShareRecordsOnlySuccessfulCompletionsWithConsent() throws {
        let (store, _, session) = try fixture()
        let recap = SessionRecap(session: session, store: store)
        let output = try XCTUnwrap(RecapRendering(recap: recap, includePhoto: false).output)
        var events: [ProductEvent] = []
        var allowed = true
        let analytics = ProductAnalytics { events.append($0) }.gated { allowed }
        let share = RecapShareSheet(item: output.item, image: output.image, title: recap.game, analytics: analytics)

        let cancel = try XCTUnwrap(share.makeActivityViewController().completionWithItemsHandler)
        XCTAssertTrue(events.isEmpty)
        cancel(nil, false, nil, nil)
        XCTAssertTrue(events.isEmpty)

        let fail = try XCTUnwrap(share.makeActivityViewController().completionWithItemsHandler)
        fail(.copyToPasteboard, true, nil, CocoaError(.fileWriteUnknown))
        XCTAssertTrue(events.isEmpty)

        let complete = try XCTUnwrap(share.makeActivityViewController().completionWithItemsHandler)
        complete(.copyToPasteboard, true, ["Synthetic share result"], nil)
        complete(.copyToPasteboard, true, nil, nil)
        XCTAssertEqual(events, [.recapShareCompleted])

        let shareAgain = try XCTUnwrap(share.makeActivityViewController().completionWithItemsHandler)
        shareAgain(.copyToPasteboard, true, nil, nil)
        XCTAssertEqual(events, [.recapShareCompleted, .recapShareCompleted])

        let completeAfterOptOut = try XCTUnwrap(share.makeActivityViewController().completionWithItemsHandler)
        allowed = false
        completeAfterOptOut(.copyToPasteboard, true, nil, nil)
        XCTAssertEqual(events, [.recapShareCompleted, .recapShareCompleted])
    }

    func testPostHogUplinkRejectsRevokedAndPreConsentUploads() async throws {
        let first = UUID().uuidString, second = UUID().uuidString
        let payload = Data("synthetic telemetry".utf8)
        let outward = URLSessionConfiguration.ephemeral
        outward.protocolClasses = [SyntheticPostHogUplink.self]

        func status(_ generation: String) async -> Int {
            let inward = URLSessionConfiguration.ephemeral
            inward.protocolClasses = [PostHogConsentProtocol.self]
            let session = URLSession(configuration: inward)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: URL(string: "https://us.i.posthog.com/ci-probe")!)
            request.httpMethod = "POST"
            request.setValue(generation, forHTTPHeaderField: PostHogConsentProtocol.key)
            do {
                let (data, response) = try await session.upload(for: request, from: payload)
                XCTAssertEqual(data, payload)
                return (response as? HTTPURLResponse)?.statusCode ?? -1
            } catch {
                return (error as NSError).code
            }
        }

        defer {
            PostHogConsentProtocol.revoke(first)
            PostHogConsentProtocol.revoke(second)
        }
        let preConsent = await status(first)
        XCTAssertEqual(preConsent, NSURLErrorCancelled)
        PostHogConsentProtocol.activateForTests(first, session: URLSession(configuration: outward))
        let allowed = await status(first)
        XCTAssertEqual(allowed, 200)
        PostHogConsentProtocol.revoke(first)
        let afterWithdrawal = await status(first)
        XCTAssertEqual(afterWithdrawal, NSURLErrorCancelled)
        PostHogConsentProtocol.activateForTests(second, session: URLSession(configuration: outward))
        let staleConsent = await status(first)
        XCTAssertEqual(staleConsent, NSURLErrorCancelled)
        let newConsent = await status(second)
        XCTAssertEqual(newConsent, 200)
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
        let provider = illustrated.item.makeItemProvider()
        XCTAssertEqual(provider.registeredTypeIdentifiers, [UTType.png.identifier])
        let exported: Data? = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: data) }
            }
        }
        XCTAssertEqual(exported, png)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let plainImage = try XCTUnwrap(plain.image.cgImage)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        XCTAssertEqual(image.width, 1_200)
        XCTAssertEqual(image.height, try XCTUnwrap(illustrated.image.cgImage).height)
        XCTAssertEqual(image.height, plainImage.height + 133 * 3)
        XCTAssertFalse(withoutPhoto.includesPhoto)
        XCTAssertTrue(withPhoto.includesPhoto)

        var gallery = session
        let otherPhoto = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).jpegData(withCompressionQuality: 0.8) {
            UIColor.systemBlue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        try gallery.appendPhoto(otherPhoto)
        gallery.coverPhotoID = gallery.photos.last?.id
        XCTAssertEqual(gallery.primaryPhoto, otherPhoto)
        let galleryRecap = SessionRecap(session: gallery, store: store)
        XCTAssertEqual(try XCTUnwrap(RecapRendering(recap: galleryRecap, includePhoto: false).output).item.data, plain.item.data)
        XCTAssertEqual(try XCTUnwrap(RecapRendering(recap: galleryRecap, includePhoto: true).output).item.data, png)

        var edited = session
        edited.id = UUID()
        edited.date = .distantFuture
        edited.notes = "Different synthetic notes"
        edited.rating = 1
        edited.photos = []
        let editedRecap = SessionRecap(session: edited, store: store)
        XCTAssertNil(editedRecap.photo)
        let editedPreview = RecapRendering(recap: editedRecap, includePhoto: false)
        XCTAssertEqual(try XCTUnwrap(editedPreview.output).item.data, plain.item.data)
        edited.photos = [SessionPhoto(data: Data([0x00]))]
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
        let sync = JournalSync(store: store, cloud: SyntheticJournalCloud())
        let profileView = ProfileView(sync: sync, onShowPlayers: {}).environment(store)
        let profile = try render(profileView)
        try store.renameMe("Synthetic renamed player")
        XCTAssertNotEqual(profile, try render(profileView))
    }

    func testArtworkRatingsPhotosAndLaunch() throws {
        let (_, _, session) = try fixture()
        XCTAssertNotEqual(try render(Stars(rating: 0)), try render(Stars(rating: 5)))
        XCTAssertNotEqual(try render(PhotoTile(data: nil)), try render(PhotoTile(data: session.primaryPhoto)))
        XCTAssertEqual(try render(PhotoTile(data: nil)), try render(PhotoTile(data: Data([0x00]))))
        XCTAssertNotEqual(try render(ForestHeader(stretch: 0)), try render(ForestHeader(stretch: 160)))

        // Compare the same launch before and after the real header handoff, even on a busy Simulator.
        let finished = expectation(description: "Launch reveals the journal header")
        try withHostedWindow(LaunchExperience { LaunchProbe(finished: finished) }) { window in
            let initial = try snapshot(window, settle: 0)
            wait(for: [finished], timeout: 10)
            XCTAssertNotEqual(initial, try snapshot(window, settle: 0))
        }
    }

    private struct LaunchProbe: View {
        @Environment(\.launchHeaderVisible) private var headerVisible
        let finished: XCTestExpectation

        var body: some View {
            Text("Synthetic launch complete")
                .onChange(of: headerVisible) { _, visible in
                    if visible { finished.fulfill() }
                }
        }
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

    func testInvitationEmailValidationAndManualEntry() throws {
        var group = InvitationGroup()
        for input in ["", "Mei", "Mei Chen", "@example.org", "guest@", "guest@example",
                      "guest@@example.org", "a b@example.org", "guest@example .org", "one@a.org,two@b.org",
                      ".guest@example.org", "guest..name@example.org", "guest.@example.org",
                      "guest@.org", "guest@ex..org", "guest@example.", "guest@ex_ample.org",
                      "guest@-example.org", "guest@example-.org", "guest@example.123",
                      "Mei <guest@example.org>", String(repeating: "a", count: 65) + "@example.org",
                      "a@" + String(repeating: "b", count: 64) + ".org",
                      "guest@" + String(repeating: "domain.", count: 36) + "org"] {
            XCTAssertNil(InvitationGroup.validatedEmail(input), input)
            XCTAssertThrowsError(try group.add(input)) { error in
                XCTAssertEqual(error as? InvitationGroup.Problem, .invalidAddress)
            }
        }
        XCTAssertTrue(group.guests.isEmpty)

        let email = "Guest+games@board-night.example.org"
        try group.add(" \n\(email)  ")
        XCTAssertEqual(group.guests.map(\.email), [email])
        XCTAssertNil(group.guests.first?.suggestion)
        XCTAssertThrowsError(try group.add(email.lowercased())) { error in
            XCTAssertEqual(error as? InvitationGroup.Problem, .duplicate)
        }
        try group.add("o'hara@example.net")
        try group.add("renée@café.example")
        XCTAssertEqual(group.guests.count, 3)
    }

    func testRecipientContactSearchUsesOnlyValidDistinctMatchingEmails() throws {
        let contact = CNMutableContact()
        contact.givenName = "Amélie"
        XCTAssertTrue(PlayerContacts.emails(from: contact).isEmpty)
        contact.emailAddresses = [
            CNLabeledValue(label: CNLabelHome, value: "  home@example.org "),
            CNLabeledValue(label: "Game night", value: "play@example.net"),
            CNLabeledValue(label: CNLabelWork, value: "work@incomplete"),
            CNLabeledValue(label: nil, value: " ")
        ]
        let addresses = PlayerContacts.emails(from: contact)
        XCTAssertEqual(addresses.map(\.email), ["home@example.org", "play@example.net"])
        XCTAssertEqual(addresses.first?.name, "Amélie")
        XCTAssertEqual(addresses.first?.label?.lowercased(),
                       CNLabeledValue<NSString>.localizedString(forLabel: CNLabelHome).lowercased())
        XCTAssertEqual(addresses.last?.label, "Game night")
        let duplicate = ContactEmail(name: "Other", label: nil, email: "PLAY@example.net")
        let contacts = addresses + [duplicate]
        XCTAssertTrue(ContactEmail.matches(contacts, query: " \n").isEmpty)
        XCTAssertTrue(ContactEmail.matches(contacts, query: "Game night").isEmpty)
        XCTAssertEqual(ContactEmail.matches(contacts, query: "  AMELIE "), addresses)
        XCTAssertEqual(ContactEmail.matches(contacts, query: "example"), addresses)
        XCTAssertEqual(ContactEmail.matches(contacts, query: "Other"), [duplicate])
        let byEmail = ContactEmail.matches(contacts, query: "PLAY@")
        XCTAssertEqual(byEmail.count, 1)
        let match = try XCTUnwrap(byEmail.first)
        XCTAssertEqual(match.email, "play@example.net")

        var group = InvitationGroup()
        try group.add(match.email)
        let data = try JSONEncoder().encode(group)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(group.guests.map(\.email), [match.email])
        for field in ["Amélie", "Game night", contact.identifier, "home@example.org"] {
            XCTAssertFalse(json.contains(field))
        }
    }

    func testRecipientAddressWithoutPersonalNameIsSearchable() {
        let card = CNMutableContact()
        card.emailAddresses = [CNLabeledValue(label: nil, value: "club@example.org")]
        let matches = ContactEmail.matches(PlayerContacts.emails(from: card), query: "club@")
        XCTAssertEqual(matches, [ContactEmail(name: nil, label: nil, email: "club@example.org")])
        card.organizationName = "Board Games Club"
        XCTAssertEqual(ContactEmail.matches(PlayerContacts.emails(from: card), query: "games").first?.name,
                       "Board Games Club")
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

    func testRecipientLookupRespectsContactsAccessAndNeverLoadsPlayers() async {
        let allowed = ContactEmail(name: "Rowan", label: nil, email: "rowan@example.org")
        func store(_ status: CNAuthorizationStatus) -> PlayerContacts {
            PlayerContacts(authorization: { status }, requestPermission: { XCTFail("Unexpected request") },
                           fetchNames: { XCTFail("Unexpected player lookup"); return [] },
                           fetchEmails: { [allowed] })
        }
        for status in [CNAuthorizationStatus.denied, .restricted, .notDetermined] {
            let contacts = store(status)
            XCTAssertEqual(contacts.needsPermission(), status == .notDetermined)
            let emails = await contacts.loadEmails()
            XCTAssertTrue(emails.isEmpty)
        }
        let full = await store(.authorized).loadEmails()
        XCTAssertEqual(full, [allowed])
        if #available(iOS 18.0, *) {
            let limited = await store(.limited).loadEmails()
            XCTAssertEqual(limited, [allowed])
        }
    }

    func testPlayerContactsAllowFullAndLimitedAccess() {
        XCTAssertFalse(PlayerContacts.canReadContacts(.notDetermined))
        XCTAssertFalse(PlayerContacts.canReadContacts(.denied))
        XCTAssertFalse(PlayerContacts.canReadContacts(.restricted))
        XCTAssertTrue(PlayerContacts.canReadContacts(.authorized))
        if #available(iOS 18.0, *) {
            XCTAssertTrue(PlayerContacts.canReadContacts(.limited))
        }
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription"))
    }
}

#if DEBUG && targetEnvironment(simulator)
private final class SyntheticPostHogUplink: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard request.value(forHTTPHeaderField: PostHogConsentProtocol.key) == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
