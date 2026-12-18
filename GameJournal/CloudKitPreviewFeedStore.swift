#if LEDGER_PREVIEW_FEED || (DEBUG && targetEnvironment(simulator))
import CloudKit

/// One zone-wide CKShare per guest. This store never receives a journal,
/// connection, contact, or production container identifier.
@MainActor final class CloudKitPreviewFeedStore: PreviewFeedStore {
    private let cloud = CloudKitSessionSharing(containerID: PreviewFeed.containerID)
    private var owned: CKDatabase { cloud.container.privateCloudDatabase }
    private var received: CKDatabase { cloud.container.sharedCloudDatabase }

    func account() async throws -> CKRecord.ID { try await cloud.account() }

    func load(account: CKRecord.ID) async throws -> PreviewFeedSnapshot {
        let inbox = try await feeds(in: received, owner: false)
        let hosting = try await feeds(in: owned, owner: true)
        try await cloud.requireAccount(account)
        return PreviewFeedSnapshot(inbox: inbox, hosting: hosting)
    }

    private func feeds(in database: CKDatabase, owner: Bool) async throws -> [PreviewFeed] {
        var result: [PreviewFeed] = []
        for zone in try await database.allRecordZones().map(\.zoneID) where PreviewFeed.nonce(in: zone) != nil {
            do {
                let (share, access) = try await checkedShare(in: zone, owner: owner)
                guard owner || access == .accepted else { continue }
                let recaps = access == .accepted ? try await records(in: zone, database: database) : []
                result.append(PreviewFeed(id: zone, access: access, link: owner ? share.url : nil, recaps: recaps))
            } catch where CloudKitSessionSharing.accessLost(error) {
                // Removal can race a zone listing. Never merge old rows back in.
                continue
            }
        }
        return result.sorted { $0.code < $1.code }
    }

    /// Start from a nil token on every refresh. Inspect *all* application
    /// fields and every page before replacing the in-memory inbox.
    private func records(in zone: CKRecordZone.ID, database: CKDatabase) async throws -> [PreviewRecap] {
        try await rawRecaps(in: zone, database: database).map {
            try PreviewRecap(record: $0, zone: zone)
        }.sorted { $0.game.day > $1.game.day }
    }

    private func rawRecaps(in zone: CKRecordZone.ID, database: CKDatabase) async throws -> [CKRecord] {
        var token: CKServerChangeToken?
        var rows: [CKRecord.ID: CKRecord] = [:]
        while true {
            let (changes, deletions, next, more) = try await database.recordZoneChanges(
                inZoneWith: zone, since: token, desiredKeys: nil, resultsLimit: 100
            )
            for (id, result) in changes {
                let record = try result.get().record
                if id.recordName == CKRecordNameZoneWideShare && record is CKShare { continue }
                rows[id] = record
            }
            for deletion in deletions { rows[deletion.recordID] = nil }
            if !more { break }
            token = next
        }
        return Array(rows.values)
    }

    private func checkedShare(in zone: CKRecordZone.ID, owner: Bool) async throws -> (CKShare, PreviewFeed.Access) {
        guard PreviewFeed.nonce(in: zone) != nil else {
            throw JournalCloudError.invalidRecord
        }
        let database = owner ? owned : received
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)
        guard let share = try await database.record(for: id) as? CKShare,
              PreviewFeed.isPrivateShare(share),
              let me = share.currentUserParticipant, owner == (me.role == .owner) else {
            throw JournalCloudError.invalidRecord
        }
        let guests = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
        guard guests.count == 1, let guest = guests.first,
              owner || me.participantID == guest.participantID,
              PreviewFeed.allows(zone: zone, participant: guest.participantID, role: guest.role,
                                 permission: guest.permission, status: guest.acceptanceStatus, owner: owner) else {
            return (share, .ended)
        }
        return (share, guest.acceptanceStatus == .accepted ? .accepted : .pending)
    }

    /// Inspect the selected zone without relying on the UI projection, then
    /// ask CloudKit itself to enforce the existing read-only share permission.
    func auditGuestAccess(_ feed: PreviewFeed, account: CKRecord.ID) async throws -> PreviewGuestAudit {
        try await cloud.requireAccount(account)
        let (_, access) = try await checkedShare(in: feed.id, owner: false)
        guard access == .accepted else { throw JournalCloudError.unavailable }
        let raw = try await rawRecaps(in: feed.id, database: received)
        guard raw.count == 1, let record = raw.first,
              let original = try? PreviewRecap(record: record, zone: feed.id),
              original == PreviewRecap(.grove) else { return .unexpectedRecords }

        // Use a valid alternate synthetic score and the fetched change tag:
        // malformed data or a stale record must not count as a permission denial.
        var correction = original
        correction.corrected = true
        try correction.write(to: record)
        try await cloud.requireAccount(account)
        let denied: Bool
        do {
            _ = try await received.save(record)
            denied = false
        } catch let error as CKError where error.code == .permissionFailure {
            denied = true
        }
        try await cloud.requireAccount(account)
        guard denied else { return .unexpectedWrite }
        let fresh = try await received.record(for: record.recordID)
        guard (try? PreviewRecap(record: fresh, zone: feed.id)) == original else { return .unexpectedWrite }
        try await cloud.requireAccount(account)
        return .passed
    }

    func perform(_ action: PreviewFeedAction, account: CKRecord.ID) async throws {
        switch action {
        case .invite(let address, let nonce):
            let matches = try await cloud.container.shareParticipants(forEmailAddresses: [address])
            guard let guest = try matches[address]?.get(), guest.userIdentity.hasiCloudAccount,
                  guest.userIdentity.userRecordID != account, !guest.participantID.isEmpty else {
                throw JournalCloudError.invalidRecord
            }
            let zone = PreviewFeed.zone(for: guest.participantID, nonce: nonce)
            let share = PreviewFeed.makeShare(in: zone)
            guest.role = .privateUser
            guest.permission = .readOnly
            share.addParticipant(guest)
            try await cloud.requireAccount(account)
            _ = try await owned.save(CKRecordZone(zoneID: zone))
            try await cloud.requireAccount(account)
            _ = try await cloud.modify([share], in: owned)
        case .accept(let invitation):
            guard case .cloud(let metadata) = invitation, PreviewFeed.canAccept(metadata) else {
                throw JournalCloudError.invalidRecord
            }
            try await cloud.requireAccount(account)
            if metadata.participantStatus == .pending {
                _ = try await cloud.container.accept(metadata)
            }
        case .publish(let feed, let recap), .remove(let feed, let recap):
            guard PreviewFeed.nonce(in: feed.id) != nil else { throw JournalCloudError.invalidRecord }
            // A delete carries only the recap ID. Read the share's change tag
            // first so a later correction conflicts with the atomic write.
            let (share, access) = try await checkedShare(in: feed.id, owner: true)
            guard access == .accepted else { throw JournalCloudError.unavailable }
            let id = recap.recordID(in: feed.id)
            let previous = try await cloud.recordIfPresent(id, in: owned)
            let saved = try previous.map { try PreviewRecap(record: $0, zone: feed.id) }
            guard saved == feed.recaps.first(where: { $0.id == recap.id }) else { throw JournalCloudError.conflict }
            try await cloud.requireAccount(account)
            if case .remove = action {
                guard saved == recap else { throw JournalCloudError.conflict }
                _ = try await cloud.modify([share], deleting: [id], in: owned)
            } else {
                let record = previous ?? CKRecord(recordType: PreviewRecap.recordType, recordID: id)
                try recap.write(to: record)
                _ = try await cloud.modify([share, record], in: owned)
            }
        case .revoke(let feed):
            _ = try await checkedShare(in: feed.id, owner: true)
            try await cloud.requireAccount(account)
            _ = try await owned.deleteRecordZone(withID: feed.id)
        case .leave(let feed):
            let (share, access) = try await checkedShare(in: feed.id, owner: false)
            guard access == .accepted else { throw JournalCloudError.unavailable }
            try await cloud.requireAccount(account)
            _ = try await received.deleteRecord(withID: share.recordID)
        }
    }
}
#endif
