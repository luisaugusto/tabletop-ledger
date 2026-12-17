import CloudKit
import Foundation

/// Stored only beside the saved entry and player IDs in the private source.
/// The account digest binds this particular invitation to both iCloud users.
struct ConnectionBinding: Codable, Equatable {
    let offer: SharedSessionRecap.ConnectionOffer
    let shareName: String
    let accounts: String
}

struct OwnerConnection: Equatable {
    enum State { case available, pending, connected }

    let id: UUID // Owner's session
    let nomination: SessionShareDraft.Nomination
    let recipient: CKRecord.ID
    let state: State
    var guestID: UUID? // nil for an original Apple-managed invitation

    var playerID: UUID { nomination.playerID }
    var requestID: UUID { nomination.connection?.offer.id ?? nomination.id }

    static func confirmed(_ links: [OwnerConnection]) -> [UUID: OwnerConnection] {
        let active = links.filter { $0.state != .available }
        let byRecipient = Dictionary(grouping: active, by: \.recipient)
        return Dictionary(grouping: active, by: \.playerID).compactMapValues { matches in
            guard matches.count == 1, let link = matches.first, link.state == .connected,
                  byRecipient[link.recipient]?.count == 1 else { return nil }
            return link
        }
    }

    // Pin the selected connection to the current session’s row. The connection's
    // original nomination and participant binding belong to a different share.
    struct Invitation: Hashable {
        let requestID: UUID
        let playerID: UUID
        let entryID: UUID
    }

    func invitation(in session: GameSession) -> Invitation? {
        guard state == .connected else { return nil }
        let matches = session.entries.filter { $0.playerID == playerID }
        guard matches.count == 1, let entry = matches.first,
              session.entries.filter({ $0.id == entry.id }).count == 1 else { return nil }
        return Invitation(requestID: requestID, playerID: playerID, entryID: entry.id)
    }

    func matches(_ session: GameSession) -> Bool {
        session.id == id && session.entries.contains {
            $0.id == nomination.entryID && $0.playerID == playerID
        }
    }
}

struct GuestConnection: Identifiable, Equatable {
    let id: String // Account-scoped received session
    let root: CKRecord.ID
    let share: CKRecord.ID
    let offer: SharedSessionRecap.ConnectionOffer
    let proposal: SharedSessionRecap.Proposal
    let player: SharedSessionRecap.PlayerScore
    let game: String
    let day: Date
    var accepted: Bool
}

extension SharedSessionRecap.ConnectionOffer {
    func markerID(proposal: UUID, zone: CKRecordZone.ID) -> CKRecord.ID {
        Self.markerID(id, proposal: proposal, zone: zone)
    }

    static func markerID(_ token: UUID, proposal: UUID, zone: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "connection-\(proposal.uuidString)-\(token.uuidString)", zoneID: zone)
    }
}

/// A recap is read-only. Ask creates a second, empty read-only hierarchy for
/// exactly its nominated participant. Only Connect accepts that invitation.
/// Leaving this share cannot revoke the recap, affect photos, or count a play.
extension CloudKitSessionSharing {
    static let markerType = "LedgerSharingConnection"

    // Only a marker referenced by this private nomination is eligible for
    // cleanup. Never follow an arbitrary shared reference for deletion.
    static func connectionMarker(_ nomination: SessionShareDraft.Nomination?, zone: CKRecordZone.ID,
                                 records: [String: CKRecord]) -> CKRecord? {
        guard let nomination, let binding = nomination.connection else { return nil }
        let id = binding.offer.markerID(proposal: nomination.id, zone: zone)
        guard let record = records[id.recordName], record.recordID == id,
              record.recordType == markerType, record.parent == nil,
              record.share == nil || record.share?.recordID.recordName == binding.shareName else { return nil }
        return record
    }

    static func connectionState(binding: ConnectionBinding?, account: CKRecord.ID, guest: CKRecord.ID,
                                participant: CKRecord.ID?, status: CKShare.ParticipantAcceptanceStatus) -> OwnerConnection.State? {
        guard guest != account, guest.recordName != CKCurrentUserDefaultName else { return nil }
        guard let binding else { return .available }
        guard guest == participant,
              binding.accounts == opaqueKey([account.recordName, guest.recordName, binding.offer.id.uuidString]) else {
            return nil
        }
        switch status {
        case .accepted: return .connected
        case .pending: return .pending
        default: return nil
        }
    }

    func ownerConnection(sessionID: UUID, share: CKShare, recap: SharedSessionRecap,
                         nomination: SessionShareDraft.Nomination, player: Player,
                         account: CKRecord.ID, marker: CKRecord?, link: CKShare?,
                         guestID: UUID? = nil) throws -> OwnerConnection? {
        guard player.id == nomination.playerID, !player.isMe,
              let proposal = recap.proposal, proposal.id == nomination.id,
              proposal.recipient == nomination.recipient, recap.players.indices.contains(proposal.row),
              recap.connectionOffer == nomination.connection?.offer,
              share.recordID.zoneID == ownerZone(account),
              let participant = share.participants.first(where: {
                  $0.role == .privateUser && $0.permission == .readOnly && $0.acceptanceStatus == .accepted &&
                  Self.recipientKey(shareID: share.recordID, participantID: $0.participantID) == proposal.recipient
              }), let guest = participant.userIdentity.userRecordID else { return nil }

        var response: CKShare.Participant?
        if let binding = nomination.connection {
            let id = binding.offer.markerID(proposal: nomination.id, zone: share.recordID.zoneID)
            guard let marker, marker.recordID == id, marker.recordType == Self.markerType, marker.parent == nil,
                  let link, marker.share?.recordID == link.recordID, link.recordID.recordName == binding.shareName,
                  link.recordID != share.recordID, link.recordID.zoneID == id.zoneID,
                  link.url == binding.offer.url else { return nil }
            try validateOwner(of: marker, account: account)
            let guests = link.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
            guard guests.count == 1, guests[0].role == .privateUser, guests[0].permission == .readOnly else { return nil }
            response = guests[0]
        }
        guard let state = Self.connectionState(binding: nomination.connection, account: account, guest: guest,
                                               participant: response?.userIdentity.userRecordID,
                                               status: response?.acceptanceStatus ?? .unknown) else { return nil }
        return OwnerConnection(id: sessionID, nomination: nomination, recipient: guest, state: state, guestID: guestID)
    }

    func updateConnection(_ expected: OwnerConnection, groupSource: CKRecord.ID?,
                          in journal: JournalStore, account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let database = container.privateCloudDatabase
        let canonical = rootID(expected.id, account: account)
        let sourceID = sourceID(for: canonical)
        guard groupSource == nil || groupSource == sourceID || groupSource == additionalSourceID(for: canonical) else {
            throw JournalCloudError.conflict
        }
        let sourceRecord = try await database.record(for: groupSource ?? sourceID)
        try validateOwner(of: sourceRecord, account: account)
        var stamp = try source(from: sourceRecord)
        let guest = stamp.group?.guests.first { $0.id == expected.guestID }
        let id = guest.map { Self.guestRoot($0, canonical: canonical) } ?? canonical
        let root = try await database.record(for: id)
        try validateOwner(of: root, account: account)
        var recap = try Self.recap(from: root)
        guard (expected.guestID == nil) == (groupSource == nil),
              guest?.id == expected.guestID,
              var nomination = guest == nil ? stamp.nomination : guest?.boundNomination,
              nomination == expected.nomination,
              let originalID = root.share?.recordID,
              let player = journal.data.players.first(where: { $0.id == expected.playerID }),
              let session = journal.data.sessions.first(where: { $0.id == expected.id }), expected.matches(session),
              journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]) else {
            throw JournalCloudError.conflict
        }
        let original = try Self.privateShare(await database.record(for: originalID))
        if let guest, Self.authorizedParticipant(guest, share: original) == nil {
            throw JournalCloudError.conflict
        }
        var marker: CKRecord?
        var link: CKShare?
        if let binding = nomination.connection {
            let markerID = binding.offer.markerID(proposal: nomination.id, zone: id.zoneID)
            marker = try await database.record(for: markerID)
            if let shareID = marker?.share?.recordID {
                link = try Self.privateShare(await database.record(for: shareID))
            }
        }
        guard try ownerConnection(sessionID: expected.id, share: original, recap: recap,
                                  nomination: nomination, player: player, account: account,
                                  marker: marker, link: link, guestID: guest?.id) == expected else {
            throw JournalCloudError.conflict
        }

        var deletes: [CKRecord.ID] = []
        if let binding = nomination.connection {
            // Stop just the connection. Delete the marker atomically with both
            // pointers so another device cannot revive it from an older stamp.
            deletes.append(binding.offer.markerID(proposal: nomination.id, zone: id.zoneID))
            nomination.connection = nil
        } else {
            let guest = try await container.shareParticipant(forUserRecordID: expected.recipient)
            guard guest.userIdentity.userRecordID == expected.recipient else { throw JournalCloudError.invalidRecord }
            guest.permission = .readOnly
            let token = UUID()
            let markerID = SharedSessionRecap.ConnectionOffer.markerID(token, proposal: nomination.id, zone: id.zoneID)
            let marker = CKRecord(recordType: Self.markerType, recordID: markerID)
            let link = CKShare(rootRecord: marker)
            link.publicPermission = .none
            link[CKShare.SystemFieldKey.title] = "Tabletop Ledger connection"
            link.addParticipant(guest)
            try await requireAccount(account)
            let saved = try await modify([marker, link], in: database)
            guard let record = saved[link.recordID], let url = try Self.privateShare(record).url else {
                throw JournalCloudError.invalidRecord
            }
            nomination.connection = ConnectionBinding(
                offer: .init(id: token, url: url), shareName: link.recordID.recordName,
                accounts: Self.opaqueKey([account.recordName, expected.recipient.recordName, token.uuidString])
            )
        }
        if let guest {
            try stamp.group?.setConnection(nomination.connection, for: guest)
        } else {
            stamp.nomination = nomination
        }
        recap.connectionOffer = nomination.connection?.offer
        try Self.encode(recap, into: root)
        try encode(stamp, into: sourceRecord)
        try await requireAccount(account)
        _ = try await modify([root, sourceRecord], deleting: deletes, in: database)
        try await requireAccount(account)
    }

    private func declineID(session: String, offer: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "declined-" + Self.opaqueKey([session, offer.uuidString]))
    }

    private func connectionMetadata(_ offer: SharedSessionRecap.ConnectionOffer, proposal: UUID,
                                    zone: CKRecordZone.ID) async throws -> CKShare.Metadata {
        // The URL is remote input. Never open it in a browser or follow it
        // outside CloudKit. Require the exact owner, zone and proposed row.
        guard offer.url.scheme == "https", let host = offer.url.host,
              host == "icloud.com" || host.hasSuffix(".icloud.com") else { throw JournalCloudError.invalidRecord }
        let metadata = try await container.shareMetadata(for: offer.url)
        guard metadata.containerIdentifier == containerID, metadata.share.publicPermission == .none,
              metadata.hierarchicalRootRecordID == offer.markerID(proposal: proposal, zone: zone),
              metadata.share.recordID.zoneID == zone, metadata.participantRole == .privateUser,
              metadata.participantPermission == .readOnly,
              metadata.participantStatus == .pending || metadata.participantStatus == .accepted else {
            throw JournalCloudError.invalidRecord
        }
        return metadata
    }

    func guestConnection(for session: ReceivedSession, account: CKRecord.ID) async throws -> GuestConnection? {
        guard let root = session.rootID, let offer = session.recap.connectionOffer,
              let proposal = session.recap.proposal, session.recap.players.indices.contains(proposal.row) else { return nil }
        let metadata = try await connectionMetadata(offer, proposal: proposal.id, zone: session.zone)
        if metadata.participantStatus == .pending {
            let id = declineID(session: session.id, offer: offer.id)
            guard try await recordIfPresent(id, in: container.privateCloudDatabase) == nil else { return nil }
        }
        try await requireAccount(account)
        return GuestConnection(id: session.id, root: root, share: metadata.share.recordID, offer: offer,
                               proposal: proposal, player: session.recap.players[proposal.row],
                               game: session.recap.game, day: session.recap.day,
                               accepted: metadata.participantStatus == .accepted)
    }

    func answerConnection(_ expected: GuestConnection, connect: Bool, account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let database = container.sharedCloudDatabase
        let root = try await database.record(for: expected.root)
        guard let share = root.share?.recordID, share != expected.share else { throw JournalCloudError.conflict }
        let current = try await fetchAccepted(expected.root, shareID: share, account: account)
        guard current.connection == expected else { throw JournalCloudError.conflict }
        if expected.accepted {
            guard !connect else { throw JournalCloudError.conflict }
            // Deleting the connection CKShare as a guest removes only this participant.
            _ = try await database.deleteRecord(withID: expected.share)
        } else if connect {
            let metadata = try await connectionMetadata(expected.offer, proposal: expected.proposal.id, zone: current.zone)
            guard metadata.share.recordID == expected.share, metadata.participantStatus == .pending else {
                throw JournalCloudError.conflict
            }
            try await requireAccount(account)
            _ = try await container.accept(metadata)
        } else {
            // Declining does not accept a share, even temporarily. Keep the
            // dismissal private across the guest's devices, independent of stats.
            let id = declineID(session: expected.id, offer: expected.offer.id)
            _ = try await container.privateCloudDatabase.save(CKRecord(recordType: Self.markerType, recordID: id))
        }
        try await requireAccount(account)
    }
}
