#if DEBUG && targetEnvironment(simulator)
import CloudKit
import Observation
import XCTest
@testable import GameJournal

@MainActor final class PreviewFeedTests: XCTestCase {
    func testOnlyExactPreviewPairIsEnabled() {
        let preview = "app.luis.GameJournal.preview"
        XCTAssertTrue(PreviewFeeds.enabled(bundle: preview, container: "iCloud." + preview))
        XCTAssertFalse(PreviewFeeds.enabled(bundle: preview, container: "iCloud.app.luis.GameJournal"))
        XCTAssertFalse(PreviewFeeds.enabled(bundle: "app.luis.GameJournal", container: PreviewFeed.containerID))
        XCTAssertFalse(PreviewFeeds.enabled(bundle: nil, container: nil))
        XCTAssertNil(PreviewFeeds.current)
    }

    func testZoneShareAndParticipantBinding() {
        let zone = PreviewFeed.zone(for: "viewer")
        let share = PreviewFeed.makeShare(in: zone)
        XCTAssertTrue(PreviewFeed.isPrivateShare(share))
        XCTAssertEqual(share.recordID.zoneID, zone)
        XCTAssertEqual(share.publicPermission, .none)
        XCTAssertNil(share[CKShare.SystemFieldKey.thumbnailImageData])
        XCTAssertNotEqual(zone, PreviewFeed.zone(for: "viewer"))
        XCTAssertFalse(zone.zoneName.contains("viewer"))
        XCTAssertFalse(zone.zoneName.hasPrefix(CloudKitSessionSharing.zonePrefix))
        share.publicPermission = .readOnly
        XCTAssertFalse(PreviewFeed.isPrivateShare(share))

        func allowed(_ id: String = "viewer", role: CKShare.ParticipantRole = .privateUser,
                     permission: CKShare.ParticipantPermission = .readOnly,
                     status: CKShare.ParticipantAcceptanceStatus = .accepted, owner: Bool = false) -> Bool {
            PreviewFeed.allows(zone: zone, participant: id, role: role, permission: permission, status: status, owner: owner)
        }
        XCTAssertTrue(allowed())
        XCTAssertTrue(allowed(status: .pending, owner: true))
        XCTAssertFalse(allowed(status: .pending))
        XCTAssertFalse(allowed(status: .removed, owner: true))
        XCTAssertFalse(allowed("different-guest"))
        XCTAssertFalse(allowed("different-guest", owner: true))
        XCTAssertFalse(allowed(role: .publicUser))
        XCTAssertFalse(allowed(permission: .readWrite))
    }

    func testRawRecordsContainOnlySampleFieldsAndRejectOtherScopes() throws {
        let zone = PreviewFeed.zone(for: "viewer")
        let other = PreviewFeed.zone(for: "other")
        let journal = CKRecordZone.ID(zoneName: "TabletopLedger-private", ownerName: CKCurrentUserDefaultName)
        for game in PreviewRecap.Game.allCases {
            var recap = PreviewRecap(game)
            let record = CKRecord(recordType: PreviewRecap.recordType, recordID: recap.recordID(in: zone))
            try recap.write(to: record)
            XCTAssertEqual(record.recordType, "LedgerPreviewRecap")
            XCTAssertEqual(Set(record.allKeys()), ["game", "day", "fern", "moss"])
            XCTAssertNil(record.parent)
            XCTAssertEqual(try PreviewRecap(record: record, zone: zone), recap)
            recap.corrected = true
            try recap.write(to: record)
            XCTAssertEqual(try PreviewRecap(record: record, zone: zone), recap)
            XCTAssertThrowsError(try PreviewRecap(record: record, zone: other))

            for (type, target) in [("LedgerRecord", zone), (PreviewRecap.recordType, journal)] {
                let wrong = CKRecord(recordType: type, recordID: recap.recordID(in: target))
                XCTAssertThrowsError(try recap.write(to: wrong))
                XCTAssertThrowsError(try PreviewRecap(record: wrong, zone: target))
            }
            record["game"] = "unapproved"
            XCTAssertThrowsError(try PreviewRecap(record: record, zone: zone))
            try recap.write(to: record)
            record["contents"] = Data([1, 2])
            XCTAssertThrowsError(try recap.write(to: record))
            XCTAssertThrowsError(try PreviewRecap(record: record, zone: zone))
        }
    }

    func testSnapshotReplacementOnEditRemovalOfflineAndRevocation() async throws {
        let source = SimulatedPreviewFeedStore()
        let feeds = PreviewFeeds(store: source)
        await feeds.refresh()
        let initial = try XCTUnwrap(feeds.snapshot.inbox.first)
        XCTAssertNotNil(feeds.lastCheck)
        XCTAssertEqual(initial.recaps, [PreviewRecap(.grove)])
        var future = PreviewRecap(.harbor)
        source.feed?.recaps.insert(future, at: 0)
        XCTAssertEqual(feeds.snapshot.inbox, [initial])
        await feeds.refresh()
        XCTAssertEqual(feeds.snapshot.inbox.first?.recaps.count, 2)
        future.corrected = true
        source.feed?.recaps = [future]
        await feeds.refresh()
        XCTAssertEqual(feeds.snapshot.inbox.first?.recaps, [future])
        feeds.offline()
        XCTAssertNil(feeds.lastCheck)
        XCTAssertTrue(feeds.snapshot.inbox.isEmpty)
        XCTAssertNotNil(feeds.problem)
        await feeds.refresh()
        XCTAssertEqual(feeds.snapshot.inbox.first?.recaps, [future])
        source.feed = nil
        await feeds.refresh()
        XCTAssertTrue(feeds.snapshot.inbox.isEmpty)
        XCTAssertNil(feeds.problem)
    }

    func testDisconnectHidesRecapsWhileRefreshIsSuspendedAndReconnectSupersedesIt() async {
        let store = ChangingAccountStore()
        let feeds = PreviewFeeds(store: store)
        await feeds.refresh()
        XCTAssertEqual(feeds.snapshot.inbox.count, 1)

        let started = expectation(description: "Refresh started")
        var pending: CheckedContinuation<Void, Never>?
        store.duringLoad = {
            store.duringLoad = nil
            await withCheckedContinuation { continuation in
                pending = continuation
                started.fulfill()
            }
        }
        let (updates, path) = AsyncStream<Bool>.makeStream()
        let monitor = Task { await feeds.monitorConnectivity(updates) }
        path.yield(true)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(feeds.busy)

        let hidden = expectation(description: "Disconnected before the read returned")
        withObservationTracking { _ = feeds.lastCheck } onChange: { hidden.fulfill() }
        path.yield(false)
        await fulfillment(of: [hidden], timeout: 2)
        XCTAssertTrue(feeds.snapshot.inbox.isEmpty)
        XCTAssertTrue(feeds.snapshot.hosting.isEmpty)
        XCTAssertNil(feeds.lastCheck)
        XCTAssertNotNil(feeds.problem)
        XCTAssertFalse(feeds.busy)

        let reconnected = expectation(description: "Reverified before the old read returned")
        withObservationTracking { _ = feeds.lastCheck } onChange: { reconnected.fulfill() }
        path.yield(true)
        await fulfillment(of: [reconnected], timeout: 2)
        let verified = feeds.snapshot.inbox
        XCTAssertEqual(verified.count, 1)
        XCTAssertNil(feeds.problem)
        path.finish()
        pending?.resume()
        await monitor.value
        XCTAssertEqual(feeds.snapshot.inbox, verified)
        XCTAssertFalse(feeds.busy)
    }

    func testQueuedRefreshCannotStartAfterDisconnect() async {
        let feeds = PreviewFeeds(store: SimulatedPreviewFeedStore())
        let (updates, path) = AsyncStream<Bool>.makeStream()
        path.yield(true)
        path.yield(false)
        path.finish()
        await feeds.monitorConnectivity(updates)
        XCTAssertNil(feeds.lastCheck)
        XCTAssertTrue(feeds.snapshot.inbox.isEmpty)
        XCTAssertNotNil(feeds.problem)
    }

    func testAccountChangeAndLateRefreshCannotRestoreVisibility() async {
        let store = ChangingAccountStore()
        let feeds = PreviewFeeds(store: store)
        await feeds.refresh()
        XCTAssertEqual(feeds.snapshot.inbox.count, 1)
        store.duringLoad = { store.id = CKRecord.ID(recordName: "changed") }
        await feeds.refresh()
        XCTAssertTrue(feeds.snapshot.inbox.isEmpty)
        XCTAssertNotNil(feeds.problem)
        store.duringLoad = { feeds.reset() }
        await feeds.refresh()
        XCTAssertTrue(feeds.snapshot.inbox.isEmpty)
        XCTAssertFalse(feeds.busy)
        store.duringLoad = nil
    }
}

@MainActor private final class ChangingAccountStore: PreviewFeedStore {
    var id = CKRecord.ID(recordName: "original")
    var duringLoad: (() async -> Void)?

    func account() async throws -> CKRecord.ID { id }
    func load(account: CKRecord.ID) async throws -> PreviewFeedSnapshot {
        await duringLoad?()
        return try await SimulatedPreviewFeedStore().load(account: account)
    }
    func perform(_ action: PreviewFeedAction, account: CKRecord.ID) async throws { XCTFail("Unexpected write") }
}
#endif
