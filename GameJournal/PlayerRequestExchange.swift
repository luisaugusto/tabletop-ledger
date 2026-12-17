import CloudKit
import CryptoKit
import Foundation

/// Use the existing Inbox envelope and routing bucket. Each account gets
/// its own ciphertext, so the guest can see/withdraw on another device.
/// The underlying record and write permission always belong to the guest.
struct PlayerRequestEnvelope: Codable {
    let host: Data
    let guest: Data

    private static func copyAddress(_ address: InvitationAddress) -> InvitationAddress {
        InvitationAddress(container: address.container, sender: address.sender,
                          recipient: address.sender, id: address.id + "-copy")
    }

    static func seal(_ intent: PlayerRequestIntent, address: InvitationAddress,
                     hostKey: Data, guestKey: Data) throws -> Data {
        let data = try JSONEncoder().encode(intent)
        let envelope = try Self(host: address.sealData(data, for: hostKey),
                                guest: copyAddress(address).sealData(data, for: guestKey))
        return try JSONEncoder().encode(envelope)
    }

    static func open(_ bytes: Data, address: InvitationAddress, key: Curve25519.KeyAgreement.PrivateKey,
                     copy: Bool = false) throws -> PlayerRequestIntent {
        guard bytes.count <= 8192, address.id.hasPrefix("match-") else { throw JournalCloudError.invalidRecord }
        let envelope = try JSONDecoder().decode(Self.self, from: bytes)
        let data = try copy ? copyAddress(address).openData(envelope.guest, using: key)
                            : address.openData(envelope.host, using: key)
        return try JSONDecoder().decode(PlayerRequestIntent.self, from: data)
    }
}

extension CloudKitSessionSharing {
    func matchRoute(_ participant: CKShare.Participant, share: CKRecord.ID, account: CKRecord.ID) -> PlayerMatchRoute? {
        PlayerMatchRoute.verified(container: containerID, owner: account.recordName, share: share,
                                  guest: participant.userIdentity.userRecordID?.recordName,
                                  participant: participant.participantID, role: participant.role,
                                  permission: participant.permission, status: participant.acceptanceStatus)
    }

    func matchRoutes(_ share: CKShare, account: CKRecord.ID) -> [(route: PlayerMatchRoute, name: String)] {
        share.participants.compactMap { participant in
            guard let route = matchRoute(participant, share: share.recordID, account: account) else { return nil }
            return (route, Self.displayName(participant.userIdentity) ?? String(localized: "A guest"))
        }
    }

    private func readIntent(_ record: CKRecord, address: InvitationAddress,
                            key: Curve25519.KeyAgreement.PrivateKey, copy: Bool) throws -> PlayerRequestIntent? {
        guard record.recordID.recordName == address.id, record.recordType == Self.messageType,
              record.creatorUserRecordID?.recordName == address.sender,
              record.lastModifiedUserRecordID == record.creatorUserRecordID else {
            throw JournalCloudError.invalidRecord
        }
        guard let bytes = record["sealedURL"] as? Data else { return nil } // Withdrawn
        return try PlayerRequestEnvelope.open(bytes, address: address, key: key, copy: copy)
    }

    /// Never turn a failed lookup into permission to overwrite a pending request.
    /// Inbox outages must also leave the read-only recap and stats usable.
    func loadRequests(in sessions: inout [ReceivedSession], account: CKRecord.ID) async throws {
        let indices = sessions.indices.filter {
            sessions[$0].recap.matches != nil && sessions[$0].matchRoute != nil &&
                (sessions[$0].recap.proposal == nil || sessions[$0].matchApproved)
        }
        guard !indices.isEmpty else { return }
        do {
            var key: Curve25519.KeyAgreement.PrivateKey?
            for start in stride(from: 0, to: indices.count, by: 200) {
                let batch = indices[start...].prefix(200)
                let ids = batch.compactMap { sessions[$0].matchRoute?.address.id }.map { CKRecord.ID(recordName: $0) }
                let database = container.publicCloudDatabase
                let records = try await database.records(for: Array(Set(ids)))
                var finished: [CKRecord] = []
                for index in batch {
                    guard let route = sessions[index].matchRoute, route.address.sender == account.recordName,
                          let result = records[CKRecord.ID(recordName: route.address.id)] else { continue }
                    do {
                        let record = try result.get()
                        if record["sealedURL"] != nil {
                            if key == nil { key = try await inboxKey(account: account) }
                            guard let key, let intent = try readIntent(record, address: route.address, key: key, copy: true),
                                  intent.root == sessions[index].rootID?.recordName else { continue }
                            let recap = sessions[index].recap
                            if recap.matches?.answers[route.answerKey]?.requestID == intent.id {
                                // Retire only the exact answer seen on the verified
                                // root. A missing offer alone could be a stale read.
                                record["bucket"] = nil
                                record["sealedURL"] = nil
                                finished.append(record)
                            }
                            sessions[index].pendingRequest = recap.pendingRow(intent, route: route) == nil ? nil : intent
                        } else {
                            sessions[index].pendingRequest = nil
                        }
                    } catch CKError.unknownItem {
                        sessions[index].pendingRequest = nil
                    } catch {
                        if SessionInbox.accountLost(error) { throw error }
                        continue
                    }
                    sessions[index].requestChecked = true
                }
                if !finished.isEmpty {
                    try await requireAccount(account)
                    // A concurrent new request wins. Failed cleanup can retry
                    // independently of the private decision and stats choice.
                    _ = try? await database.modifyRecords(saving: finished, deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged, atomically: false)
                }
            }
        } catch {
            if SessionInbox.accountLost(error) { throw error }
        }
        try await requireAccount(account)
    }

    func changeRequest(in session: ReceivedSession, offer: UUID?, account: CKRecord.ID) async throws -> ReceivedSession {
        guard let route = session.matchRoute, route.address.sender == account.recordName,
              let root = session.rootID, route.address.recipient == root.zoneID.ownerName,
              root.zoneID.zoneName == ownerZone(CKRecord.ID(recordName: root.zoneID.ownerName)).zoneName,
              session.requestChecked else { throw JournalCloudError.conflict }
        let address = route.address
        let database = container.publicCloudDatabase
        let id = CKRecord.ID(recordName: address.id)
        let key = try await inboxKey(account: account)
        let previous = try await recordIfPresent(id, in: database)
        let old = try previous.flatMap { try readIntent($0, address: address, key: key, copy: true) }
        let record = previous ?? CKRecord(recordType: Self.messageType, recordID: id)
        var next: PlayerRequestIntent?
        if let offer {
            guard session.canRequest, session.recap.requestRows.values.contains(offer),
                  old.flatMap({ session.recap.pendingRow($0, route: route) }) == nil else {
                throw JournalCloudError.conflict
            }
            let owner = CKRecord.ID(recordName: address.recipient)
            let profile = try await database.record(for: owner)
            guard profile.recordType == CKRecord.SystemType.userRecord, profile.recordID == owner,
                  profile.lastModifiedUserRecordID == owner, let hostKey = profile[Self.publicKeyField] as? Data else {
                throw JournalCloudError.unavailable
            }
            let intent = PlayerRequestIntent(id: UUID(), root: root.recordName, offer: offer)
            record["bucket"] = InvitationAddress.bucket(for: hostKey)
            record["sealedURL"] = try PlayerRequestEnvelope.seal(intent, address: address, hostKey: hostKey,
                                                                 guestKey: key.publicKey.rawRepresentation)
            next = intent
        } else {
            // A conditional update, not a delete by ID: a second device may
            // have already withdrawn this request and posted a new one.
            guard let old, session.pendingRequest == old else { throw JournalCloudError.conflict }
            record["bucket"] = nil
            record["sealedURL"] = nil
        }
        var current = try await verifyRecap(session, account: account)
        guard current == session else { throw JournalCloudError.conflict }
        let (saved, _) = try await database.modifyRecords(saving: [record], deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged, atomically: false)
        guard let result = saved[id] else { throw JournalCloudError.conflict }
        _ = try result.get()
        try await requireAccount(account)
        current.pendingRequest = next
        return current
    }

    struct RequestSource {
        let record: CKRecord
        let stamp: SessionShareDraft.Source
        let guest: InvitationGroup.Guest?
        let otherGroup: InvitationGroup?
    }

    // A session with both invitation types has two private sources. Match the
    // requested root against the current roster, never just its name prefix.
    func requestSource(for root: String, canonical: CKRecord.ID,
                       records: [String: CKRecord]) throws -> RequestSource? {
        if root == canonical.recordName {
            guard let record = records[sourceID(for: canonical).recordName] else { return nil }
            let stamp = try source(from: record)
            guard stamp.group == nil else { return nil }
            let sibling = records[additionalSourceID(for: canonical).recordName]
            return RequestSource(record: record, stamp: stamp, guest: nil, otherGroup: try sibling.map(source(from:))?.group)
        }
        let id = try groupSourceID(for: canonical, records: records)
        guard let record = records[id.recordName] else { return nil }
        let stamp = try source(from: record)
        guard let guest = stamp.group?.guests.first(where: {
            Self.guestRoot($0, canonical: canonical).recordName == root
        }) else { return nil }
        return RequestSource(record: record, stamp: stamp, guest: guest, otherGroup: nil)
    }

    private struct Review {
        let request: PlayerRequest
        let route: PlayerMatchRoute
        let session: GameSession
        let source: RequestSource
        let share: CKShare
        let root: CKRecord
        let original: (root: CKRecord, reservations: LegacyPlayerReservations)?
        var recap: SharedSessionRecap
    }

    /// Derive record IDs from a locally owned session, never from the
    /// untrusted public message alone. Only a currently accepted participant
    /// with the matching CloudKit writer identity can produce a review.
    private func review(_ delivery: PlayerRequestDelivery, sessionID: UUID,
                        journal: JournalStore, account: CKRecord.ID) async throws -> Review? {
        let database = container.privateCloudDatabase
        let canonical = rootID(sessionID, account: account)
        let ids = [canonical, sourceID(for: canonical), additionalSourceID(for: canonical)]
        let results = try await database.records(for: ids)
        var records: [String: CKRecord] = [:]
        for id in ids {
            guard let result = results[id] else { throw JournalCloudError.unavailable }
            do {
                let record = try result.get()
                try validateOwner(of: record, account: account)
                records[id.recordName] = record
            } catch CKError.unknownItem { continue }
        }
        guard let source = try requestSource(for: delivery.intent.root, canonical: canonical, records: records)
        else { return nil }
        let root: CKRecord
        if let guest = source.guest {
            root = try await database.record(for: Self.guestRoot(guest, canonical: canonical))
        } else {
            guard let original = records[canonical.recordName] else { return nil }
            root = original
        }
        try validateOwner(of: root, account: account)
        let recap = try Self.recap(from: root)
        guard let shareID = root.share?.recordID, shareID.zoneID == canonical.zoneID else { return nil }
        let share = try Self.privateShare(await database.record(for: shareID))
        if let guest = source.guest, Self.authorizedParticipant(guest, share: share)?.status != .accepted {
            return nil
        }
        let matches = matchRoutes(share, account: account).filter { $0.route.address == delivery.address }
        guard matches.count == 1, let match = matches.first,
              let session = journal.data.sessions.first(where: { $0.id == sessionID }) else { return nil }
        let draft = SessionShareDraft(session: session, journal: journal, keepingDay: recap.day)
        guard let request = draft.review(delivery, route: match.route, name: match.name, session: session,
                                         published: recap, shareID: shareID, stamp: source.stamp, guest: source.guest),
              source.otherGroup?.guests.contains(where: { $0.suggestion?.entryID == request.entryID }) != true
        else { return nil }
        var original: (root: CKRecord, reservations: LegacyPlayerReservations)?
        if source.guest != nil, let legacy = records[canonical.recordName],
           let reservations = try legacyReservations(for: canonical, records: records, session: session,
                                                      draft: draft, account: account) {
            guard !reservations.entryIDs.contains(request.entryID) else { return nil }
            original = (legacy, reservations)
        }
        return Review(request: request, route: match.route, session: session, source: source,
                      share: share, root: root, original: original, recap: recap)
    }

    func requestSessions(in owned: OwnerInvitations, account: CKRecord.ID) -> [String: UUID] {
        var sessions: [String: UUID] = [:]
        for id in owned.legacy.keys {
            sessions[rootID(id, account: account).recordName] = id
        }
        for (id, share) in owned.groups {
            let canonical = rootID(id, account: account)
            for guest in share.group?.guests ?? [] where share.invitationStatuses[guest.id] == .accepted {
                sessions[Self.guestRoot(guest, canonical: canonical).recordName] = id
            }
        }
        return sessions
    }

    func playerRequests(_ deliveries: [String: PlayerRequestDelivery], owned: OwnerInvitations,
                        journal: JournalStore, account: CKRecord.ID) async throws -> [PlayerRequest] {
        guard !deliveries.isEmpty else { return [] }
        let sessions = requestSessions(in: owned, account: account)
        var requests: [PlayerRequest] = []
        for delivery in deliveries.values {
            guard let id = sessions[delivery.intent.root] else { continue }
            do {
                if let checked = try await review(delivery, sessionID: id, journal: journal, account: account) {
                    requests.append(checked.request)
                }
            } catch where SessionInbox.accessEnded(error) { continue }
        }
        try await requireAccount(account)
        return requests
    }

    func answerRequest(_ request: PlayerRequest, approve: Bool, journal: JournalStore,
                       account: CKRecord.ID) async throws {
        let key = try await inboxKey(account: account)
        guard var current = try await review(request.delivery, sessionID: request.sessionID,
                                             journal: journal, account: account),
              current.request == request else { throw JournalCloudError.conflict }
        var stamp = current.source.stamp
        try stamp.answer(request, approve: approve, route: current.route, session: current.session,
                         ownerID: journal.me.id, guest: current.source.guest, recap: &current.recap)
        try encode(stamp, into: current.source.record)
        try Self.encode(current.recap, into: current.root)
        // Include the fetched share's change tag to conflict with revocation.
        // No participant, access setting, connection or stats record changes.
        var saving: [CKRecord] = [current.root, current.source.record, current.share]
        if approve, let original = current.original {
            try original.reservations.reserve([request.entryID], on: original.root)
            saving.append(original.root)
        }
        if approve, let group = stamp.group ?? current.source.otherGroup {
            // Retire the reserved offer in every competing view-only hierarchy
            // in the same transaction, even if the row is freed before polling.
            let canonical = rootID(request.sessionID, account: account)
            let ids = group.guests.filter { $0.suggestion == nil }.map { Self.guestRoot($0, canonical: canonical) }
            if !ids.isEmpty {
                let draft = SessionShareDraft(session: current.session, journal: journal)
                let records = try await container.privateCloudDatabase.records(for: ids)
                for id in ids {
                    guard let root = try records[id]?.get() else { throw JournalCloudError.conflict }
                    try validateOwner(of: root, account: account)
                    var recap = try Self.recap(from: root)
                    guard let rows = recap.rowIDs, rows.indices.contains(request.row),
                          let share = root.share?.recordID,
                          rows == draft.recap(for: share).rowIDs
                    else { throw JournalCloudError.conflict }
                    if recap.matches?.offers.removeValue(forKey: rows[request.row]) != nil {
                        try Self.encode(recap, into: root)
                        saving.append(root)
                    }
                }
            }
        }
        let address = request.delivery.address
        let message = try await container.publicCloudDatabase.record(for: CKRecord.ID(recordName: address.id))
        try await requireAccount(account)
        guard try readIntent(message, address: address, key: key, copy: false) == request.delivery.intent,
              journal.error == nil, journal.data.sessions.contains(current.session),
              journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName]) else {
            throw JournalCloudError.conflict
        }
        _ = try await modify(saving, in: container.privateCloudDatabase)
        try await requireAccount(account)
    }
}
