#if LEDGER_PREVIEW_FEED || (DEBUG && targetEnvironment(simulator))
import CloudKit
import Observation

/// The experiment has no journal input. Only these two examples can cross
/// the CloudKit boundary, even when someone else produced the record.
struct PreviewRecap: Identifiable, Equatable {
    enum Game: String, CaseIterable {
        case grove, harbor

        var title: String { self == .grove ? "Lantern Grove" : "Harbor Lights" }
        var day: String { self == .grove ? "2026-12-12" : "2026-12-16" }
        var fern: Int { self == .grove ? 42 : 36 }
        var moss: Int { self == .grove ? 38 : 39 }
    }

    static let recordType = "LedgerPreviewRecap"
    let game: Game
    var corrected = false
    var id: Game { game }
    var fern: Int { game.fern + (corrected ? 5 : 0) }

    init(_ game: Game) { self.game = game }

    func recordID(in zone: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: game.rawValue, zoneID: zone)
    }

    private static let fields: Set<String> = ["game", "day", "fern", "moss"]

    func write(to record: CKRecord) throws {
        let zone = record.recordID.zoneID
        guard PreviewFeed.nonce(in: zone) != nil, record.recordType == Self.recordType,
              record.recordID == recordID(in: zone), record.parent == nil,
              Set(record.allKeys()).isSubset(of: Self.fields) else { throw JournalCloudError.invalidRecord }
        record["game"] = game.title
        record["day"] = game.day
        record["fern"] = fern
        record["moss"] = game.moss
    }

    init(record: CKRecord, zone: CKRecordZone.ID) throws {
        guard PreviewFeed.nonce(in: zone) != nil, record.recordType == Self.recordType, record.recordID.zoneID == zone,
              record.parent == nil, let game = Game(rawValue: record.recordID.recordName),
              Set(record.allKeys()) == Self.fields,
              record["game"] as? String == game.title, record["day"] as? String == game.day,
              record["moss"] as? Int == game.moss, let score = record["fern"] as? Int,
              score == game.fern || score == game.fern + 5 else { throw JournalCloudError.invalidRecord }
        self.game = game
        corrected = score != game.fern
    }
}

struct PreviewFeed: Identifiable, Equatable {
    enum Access { case pending, accepted, ended }

    static let prefix = "LedgerPreviewFeed-"
    static let shareType = "app.luis.GameJournal.preview.recap-feed"
    static let containerID = "iCloud.app.luis.GameJournal.preview"

    let id: CKRecordZone.ID
    let access: Access
    var link: URL?
    var recaps: [PreviewRecap]
    var code: String { String(id.zoneName.dropFirst(Self.prefix.count).prefix(8)) }

    // A fresh zone per invitation. Bind it to the original participant, so
    // even replacing the only guest cannot redirect subsequent writes.
    static func zone(for participant: String, nonce: UUID = UUID()) -> CKRecordZone.ID {
        let digest = CloudKitSessionSharing.opaqueKey([nonce.uuidString, participant])
        return CKRecordZone.ID(zoneName: prefix + nonce.uuidString + "-" + digest, ownerName: CKCurrentUserDefaultName)
    }

    static func nonce(in zone: CKRecordZone.ID) -> UUID? {
        let suffix = zone.zoneName.dropFirst(prefix.count)
        guard zone.zoneName.hasPrefix(prefix), suffix.count == 36 + 1 + 64,
              suffix.dropFirst(36).first == "-", suffix.suffix(64).allSatisfy(\.isHexDigit) else { return nil }
        return UUID(uuidString: String(suffix.prefix(36)))
    }

    static func allows(zone: CKRecordZone.ID, participant: String, role: CKShare.ParticipantRole,
                       permission: CKShare.ParticipantPermission, status: CKShare.ParticipantAcceptanceStatus,
                       owner: Bool) -> Bool {
        guard let nonce = nonce(in: zone), !participant.isEmpty,
              Self.zone(for: participant, nonce: nonce).zoneName == zone.zoneName,
              role == .privateUser, permission == .readOnly else { return false }
        return status == .accepted || (owner && status == .pending)
    }

    static func makeShare(in zone: CKRecordZone.ID) -> CKShare {
        let share = CKShare(recordZoneID: zone)
        share.publicPermission = .none
        share[CKShare.SystemFieldKey.title] = "Ledger Preview recap feed"
        share[CKShare.SystemFieldKey.shareType] = shareType
        return share
    }

    static func isPrivateShare(_ share: CKShare) -> Bool {
        share.recordID.recordName == CKRecordNameZoneWideShare && nonce(in: share.recordID.zoneID) != nil &&
            share[CKShare.SystemFieldKey.shareType] as? String == shareType && share.publicPermission == .none
    }

    static func canAccept(_ metadata: CKShare.Metadata) -> Bool {
        metadata.containerIdentifier == containerID && metadata.hierarchicalRootRecordID == nil &&
            isPrivateShare(metadata.share) &&
            metadata.participantRole == .privateUser && metadata.participantPermission == .readOnly &&
            (metadata.participantStatus == .pending || metadata.participantStatus == .accepted)
    }
}

struct PreviewFeedSnapshot {
    var inbox: [PreviewFeed] = []
    var hosting: [PreviewFeed] = []
}

enum PreviewFeedInvitation {
    case cloud(CKShare.Metadata)
    #if DEBUG && targetEnvironment(simulator)
    case simulated(CKRecordZone.ID)
    #endif

    var zone: CKRecordZone.ID {
        switch self {
        case .cloud(let metadata): metadata.share.recordID.zoneID
        #if DEBUG && targetEnvironment(simulator)
        case .simulated(let id): id
        #endif
        }
    }
}

enum PreviewFeedAction {
    case invite(address: String, nonce: UUID)
    case accept(PreviewFeedInvitation)
    case publish(PreviewFeed, PreviewRecap)
    case remove(PreviewFeed, PreviewRecap)
    case revoke(PreviewFeed)
    case leave(PreviewFeed)
}

enum PreviewGuestAudit {
    case passed, unexpectedRecords, unexpectedWrite, inconclusive

    var message: String {
        switch self {
        case .passed: "Passed: this guest can see only the Lantern Grove sample and its private share. CloudKit denied the score edit, and the score stayed unchanged."
        case .unexpectedRecords: "No write was attempted. Use an accepted test feed containing only unedited Lantern Grove."
        case .unexpectedWrite: "Failed: CloudKit accepted an edit or the sample score changed. Ask the host to check this test feed."
        case .inconclusive: "Inconclusive: CloudKit did not return a verified permission denial and unchanged score. Refresh and check the connection before retrying."
        }
    }
}

@MainActor protocol PreviewFeedStore {
    func account() async throws -> CKRecord.ID
    func load(account: CKRecord.ID) async throws -> PreviewFeedSnapshot
    func perform(_ action: PreviewFeedAction, account: CKRecord.ID) async throws
}

@MainActor @Observable final class PreviewFeeds {
    static func enabled(bundle: String?, container: String?) -> Bool {
        bundle == "app.luis.GameJournal.preview" && container == PreviewFeed.containerID
    }

    static let current: PreviewFeeds? = {
        let preview = enabled(bundle: Bundle.main.bundleIdentifier,
                              container: Bundle.main.object(forInfoDictionaryKey: "JournalCloudContainer") as? String)
        #if targetEnvironment(simulator)
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if preview || (environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil && environment["TABLETOP_LEDGER_TEST_FEED"] == "1") {
            return PreviewFeeds(store: SimulatedPreviewFeedStore())
        }
        #endif
        return nil
        #else
        guard preview else { return nil }
        return PreviewFeeds(store: CloudKitPreviewFeedStore())
        #endif
    }()

    private let store: PreviewFeedStore
    private var account: CKRecord.ID?
    private var generation = 0
    private(set) var snapshot = PreviewFeedSnapshot()
    private(set) var busy = false
    private(set) var lastCheck: Date?
    private(set) var problem: String?
    private(set) var rejectedInvitation = false
    private(set) var guestAudit: (zone: CKRecordZone.ID, result: PreviewGuestAudit)?
    var presented = false
    var invitation: PreviewFeedInvitation?

    var isSimulation: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    init(store: PreviewFeedStore) { self.store = store }

    func receive(_ metadata: CKShare.Metadata) {
        presented = true
        rejectedInvitation = !PreviewFeed.canAccept(metadata)
        guard !rejectedInvitation else {
            invitation = nil
            return
        }
        invitation = .cloud(metadata)
    }

    func reset() {
        generation += 1
        busy = false
        account = nil
        snapshot = PreviewFeedSnapshot()
        lastCheck = nil
        rejectedInvitation = false
        invitation = nil
        problem = nil
        guestAudit = nil
    }

    func monitorConnectivity(_ updates: AsyncStream<Bool>) async {
        await withDiscardingTaskGroup { group in
            for await connected in updates {
                guard !Task.isCancelled else { break }
                guard connected else {
                    offline()
                    continue
                }
                // Keep consuming path changes while CloudKit is suspended. A
                // disconnect also invalidates refreshes that have yet to start.
                let request = generation
                group.addTask { @MainActor in
                    guard !Task.isCancelled, request == self.generation else { return }
                    await self.refresh()
                }
            }
        }
    }

    func offline() {
        reset()
        problem = "Offline. Recaps are hidden until access can be verified."
    }

    func auditGuestAccess(_ feed: PreviewFeed) async {
        guard !busy, let account, snapshot.inbox.contains(feed),
              let liveStore = store as? CloudKitPreviewFeedStore else { return }
        let request = generation
        busy = true
        guestAudit = nil
        defer { if request == generation { busy = false } }
        let result: PreviewGuestAudit
        do {
            result = try await liveStore.auditGuestAccess(feed, account: account)
        } catch {
            result = .inconclusive
        }
        guard request == generation else { return }
        guestAudit = (feed.id, result)
    }

    func refresh(after action: PreviewFeedAction? = nil) async {
        guard !busy else { return }
        busy = true
        problem = nil
        let request = generation
        defer { if request == generation { busy = false } }
        do {
            let current = try await store.account()
            guard request == generation else { return }
            if let action {
                guard current == account else { throw JournalCloudError.accountChanged }
                try await store.perform(action, account: current)
                guard request == generation else { return }
                if case .accept = action { invitation = nil }
            }
            let next = try await store.load(account: current)
            guard request == generation else { return }
            guard try await store.account() == current else { throw JournalCloudError.accountChanged }
            guard request == generation else { return }
            account = current
            snapshot = next
            lastCheck = .now
        } catch {
            guard request == generation else { return }
            reset()
            switch error {
            case JournalCloudError.invalidRecord:
                problem = "Check the test address, share permissions and sample record fields. Refresh before retrying."
            case JournalCloudError.accountChanged:
                problem = "The Apple Account changed. Refresh and reopen the invitation."
            case JournalCloudError.conflict:
                problem = "The feed changed. Refresh before editing."
            default:
                problem = "Couldn’t verify access. Check iCloud and your connection, then refresh before retrying."
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Both tabs show the same synthetic feed from opposite sides. No iCloud
/// account, invitation URL or journal is used by the Simulator.
@MainActor final class SimulatedPreviewFeedStore: PreviewFeedStore {
    var feed: PreviewFeed? = PreviewFeed(id: PreviewFeed.zone(for: "simulated-guest"), access: .accepted,
                                        recaps: [PreviewRecap(.grove)])
    func account() async throws -> CKRecord.ID { CKRecord.ID(recordName: "simulated") }

    func load(account: CKRecord.ID) async throws -> PreviewFeedSnapshot {
        guard let feed else { return PreviewFeedSnapshot() }
        return PreviewFeedSnapshot(inbox: feed.access == .accepted ? [feed] : [], hosting: [feed])
    }

    func perform(_ action: PreviewFeedAction, account: CKRecord.ID) async throws {
        switch action {
        case .publish(_, let recap):
            feed?.recaps.removeAll { $0.id == recap.id }
            feed?.recaps.append(recap)
            feed?.recaps.sort { $0.game.day > $1.game.day }
        case .remove(_, let recap): feed?.recaps.removeAll { $0.id == recap.id }
        case .revoke, .leave: feed = nil
        case .invite(let address, let nonce):
            guard feed == nil, address == "guest@example.invalid" else { throw JournalCloudError.invalidRecord }
            feed = PreviewFeed(id: PreviewFeed.zone(for: "simulated-guest", nonce: nonce), access: .pending, recaps: [])
        case .accept(let invitation):
            guard case .simulated(let zone) = invitation, feed?.id == zone, feed?.access == .pending else {
                throw JournalCloudError.invalidRecord
            }
            feed = PreviewFeed(id: zone, access: .accepted, recaps: [])
        }
    }
}
#endif
#endif
