import CloudKit
import Foundation

/// One replaceable mailbox per accepted participant, even when several
/// people accepted the same system share. Neither names nor positions route it.
struct PlayerMatchRoute: Equatable {
    let recipient: String
    let address: InvitationAddress

    // Derive the shared lookup key separately. Readers of the public
    // mailbox cannot derive it from that record's name.
    let answerKey: String

    init(container: String, owner: String, guest: String, share: String, recipient: String) {
        self.recipient = recipient
        let scope = [container, owner, guest, share, recipient]
        answerKey = CloudKitSessionSharing.opaqueKey(["answer"] + scope)
        let id = "match-" + CloudKitSessionSharing.opaqueKey(scope)
        address = InvitationAddress(container: container, sender: guest, recipient: owner, id: id)
    }

    @MainActor static func verified(container: String, owner: String, share: CKRecord.ID, guest: String?,
                                    participant: String, role: CKShare.ParticipantRole,
                                    permission: CKShare.ParticipantPermission,
                                    status: CKShare.ParticipantAcceptanceStatus) -> Self? {
        guard role == .privateUser, permission == .readOnly, status == .accepted,
              let guest, guest != owner, guest != CKCurrentUserDefaultName,
              !guest.isEmpty, !participant.isEmpty else { return nil }
        let key = CloudKitSessionSharing.recipientKey(shareID: share, participantID: participant)
        return Self(container: container, owner: owner, guest: guest, share: share.recordName, recipient: key)
    }
}

/// Only this opaque reference is encrypted for delivery. The host obtains
/// every visible detail from the verified share and the saved session.
struct PlayerRequestIntent: Codable, Equatable {
    let id: UUID
    let root: String
    let offer: UUID
}

struct PlayerRequestDelivery: Equatable {
    let address: InvitationAddress
    let intent: PlayerRequestIntent
}

struct PlayerRequest: Identifiable, Equatable {
    let delivery: PlayerRequestDelivery
    let sessionID: UUID
    let entryID: UUID
    let playerID: UUID
    let guestID: UUID?
    let guestName: String
    let game: String
    let date: Date
    let row: Int
    let player: SharedSessionRecap.PlayerScore
    let winnerCount: Int

    var id: String { CloudKitSessionSharing.opaqueKey([delivery.address.id, delivery.intent.id.uuidString]) }

    // A cached review must disappear immediately after a local invitation
    // edit, even if another share of the same session is still active.
    func isAvailable(in owned: CloudKitSessionSharing.OwnerInvitations) -> Bool {
        let legacy = owned.legacy[sessionID]
        let group = owned.groups[sessionID]
        guard legacy?.reservedEntryIDs.contains(entryID) != true,
              group?.group?.guests.contains(where: { $0.suggestion?.entryID == entryID }) != true else { return false }
        guard let guestID else { return legacy != nil }
        return group?.invitationStatuses[guestID] == .accepted &&
            group?.group?.guests.contains(where: { $0.id == guestID && $0.suggestion == nil }) == true
    }

    func matches(_ session: GameSession) -> Bool {
        guard session.id == sessionID, session.date == date, session.game == game,
              session.entries.indices.contains(row) else { return false }
        let entry = session.entries[row]
        return entry.id == entryID && entry.playerID == playerID && entry.isWinner == player.isWinner &&
            session.finalScore(for: entry) == player.score
    }
}

extension SharedSessionRecap {
    /// Don't infer eligibility from a position, a private link or a display
    /// name. A malformed/legacy roster has no selectable rows.
    var requestRows: [Int: UUID] {
        guard let matches, let rowIDs, rowIDs.count == players.count,
              Set(rowIDs).count == players.count, !rowIDs.contains(""),
              Set(matches.offers.values).count == matches.offers.count else { return [:] }
        var result: [Int: UUID] = [:]
        for (index, token) in rowIDs.enumerated() { result[index] = matches.offers[token] }
        return result
    }

    /// Reconcile on the owner. A score correction or reorder keeps an offer,
    /// while removal, reassignment or revocation retires the previous grant.
    mutating func updateMatches(from previous: Matches?, eligible: Set<Int>, active: Set<String>,
                                group: Bool = false) {
        guard let rowIDs, rowIDs.count == players.count, Set(rowIDs).count == players.count else {
            matches = nil
            return
        }
        var next = Matches()
        var available = Set(rowIDs.indices.filter { eligible.contains($0) && $0 != proposal?.row }.map { rowIDs[$0] })
        for (key, answer) in previous?.answers ?? [:] where active.contains(key) {
            if let token = answer.rowToken {
                if group {
                    guard let proposal, proposal.id == answer.proposalID,
                          rowIDs.indices.contains(proposal.row), rowIDs[proposal.row] == token else { continue }
                } else {
                    guard available.remove(token) != nil else { continue }
                }
            }
            next.answers[key] = answer
        }
        if !group || proposal == nil {
            for token in available { next.offers[token] = previous?.offers[token] ?? UUID() }
        }
        matches = next
    }

    func pendingRow(_ intent: PlayerRequestIntent, route: PlayerMatchRoute) -> Int? {
        let answer = matches?.answers[route.answerKey]
        guard proposal?.recipient != route.recipient, answer?.proposalID == nil,
              answer?.requestID != intent.id else { return nil }
        return requestRows.first { $0.value == intent.offer }?.key
    }

    /// Project one verified viewer's answer into the existing participation
    /// path. An approval is independent of the viewer's private stats choice.
    mutating func applyMatch(for route: PlayerMatchRoute) -> Bool {
        guard let answer = matches?.answers[route.answerKey], let token = answer.rowToken,
              let id = answer.proposalID, let rowIDs, rowIDs.count == players.count,
              Set(rowIDs).count == players.count, let row = rowIDs.firstIndex(of: token),
              matches?.offers[token] == nil else { return false }
        let approved = Proposal(id: id, row: row, recipient: route.recipient)
        guard proposal == nil || proposal == approved else { return false }
        proposal = approved
        return true
    }
}

/// A session can have an Apple-managed share alongside addressed invitations.
/// Translate only the original share's stable tokens back to local entries.
/// Neither the original participants nor their answers go into guest roots.
struct LegacyPlayerReservations {
    let entryIDs: Set<UUID>
    private let tokens: [UUID: String]

    init(session: GameSession, draft: SessionShareDraft, shareID: CKRecord.ID,
         published: SharedSessionRecap, nomination: SessionShareDraft.Nomination?) throws {
        guard session.id == draft.sessionID, let rows = draft.recap(for: shareID).rowIDs,
              rows.count == session.entries.count, Set(session.entries.map(\.id)).count == rows.count else {
            throw JournalCloudError.conflict
        }
        tokens = Dictionary(uniqueKeysWithValues: zip(session.entries.map(\.id), rows))
        let approved = Set(published.matches?.answers.values.compactMap(\.rowToken) ?? [])
        var reserved = Set(tokens.compactMap { approved.contains($0.value) ? $0.key : nil })
        if let nomination, session.entries.contains(where: {
            $0.id == nomination.entryID && $0.playerID == nomination.playerID
        }) {
            reserved.insert(nomination.entryID)
        }
        entryIDs = reserved
    }

    // Save the original root with its change tag whenever an addressed guest
    // gets a new row. A competing original approval must conflict, even while
    // creating the first addressed invitation for an existing session.
    @MainActor func reserve(_ entries: Set<UUID>, on root: CKRecord) throws {
        guard entries.isDisjoint(with: entryIDs) else { throw InvitationGroup.Problem.reserved }
        var recap = try CloudKitSessionSharing.recap(from: root)
        for entry in entries {
            guard let token = tokens[entry] else { throw JournalCloudError.conflict }
            recap.matches?.offers[token] = nil
        }
        try CloudKitSessionSharing.encode(recap, into: root)
    }
}

extension SessionShareDraft {
    func eligibleRows(in session: GameSession, group: InvitationGroup? = nil,
                      excluding original: Set<UUID> = []) -> Set<Int> {
        let reserved = original.union(group?.guests.compactMap { $0.suggestion?.entryID } ?? [])
        guard session.id == sessionID else { return [] }
        return requestableRows.filter { session.entries.indices.contains($0) && !reserved.contains(session.entries[$0].id) }
    }

    /// Validate both the saved identity and the current published version.
    /// Run for discovery and again on the freshly fetched records at decision time.
    @MainActor
    func review(_ delivery: PlayerRequestDelivery, route: PlayerMatchRoute, name: String,
                session: GameSession, published: SharedSessionRecap, shareID: CKRecord.ID,
                stamp: Source, guest: InvitationGroup.Guest?) -> PlayerRequest? {
        let expected = recap(for: shareID)
        guard delivery.address == route.address, session.id == sessionID, session.entries.count == published.players.count,
              source.canReplace(stamp), stamp.date == session.date,
              published.players == expected.players, published.game == expected.game,
              published.rowIDs == expected.rowIDs, published.day == expected.day,
              let row = published.pendingRow(delivery.intent, route: route),
              eligibleRows(in: session, group: stamp.group).contains(row) else { return nil }
        if let group = stamp.group {
            guard let guest, group.guests.contains(guest), guest.suggestion == nil,
                  guest.binding?.recipientKey == route.recipient,
                  guest.binding?.shareName == shareID.recordName else { return nil }
        } else {
            guard guest == nil, stamp.nomination?.recipient != route.recipient,
                  stamp.nomination?.entryID != session.entries[row].id else { return nil }
        }
        let entry = session.entries[row]
        return PlayerRequest(delivery: delivery, sessionID: sessionID, entryID: entry.id, playerID: entry.playerID,
                             guestID: guest?.id, guestName: name, game: session.game, date: session.date,
                             row: row, player: published.players[row], winnerCount: published.winnerCount)
    }
}

extension SessionShareDraft.Source {
    /// The caller saves the source change tag and affected roots atomically.
    /// Group suggestions share the same reservation as approved requests.
    mutating func answer(_ request: PlayerRequest, approve: Bool, route: PlayerMatchRoute,
                         session: GameSession, ownerID: UUID, guest: InvitationGroup.Guest?,
                         recap: inout SharedSessionRecap) throws {
        let intent = request.delivery.intent
        guard request.matches(session), request.guestID == guest?.id, request.delivery.address == route.address,
              request.playerID != ownerID, recap.pendingRow(intent, route: route) == request.row,
              let token = recap.rowIDs?[request.row], nomination?.entryID != request.entryID,
              nomination?.recipient != route.recipient else { throw JournalCloudError.conflict }
        var proposalID: UUID?
        if var current = group {
            guard let guest, current.guests.contains(guest), guest.suggestion == nil,
                  guest.binding?.recipientKey == route.recipient,
                  current.reservation(for: session.entries[request.row], except: guest) == nil else {
                throw JournalCloudError.conflict
            }
            if approve {
                try current.suggest(session.entries[request.row], to: guest, session: session, ownerID: ownerID)
                try current.validate(session: session, ownerID: ownerID)
                guard let updated = current.guests.first(where: { $0.id == guest.id }),
                      let id = updated.suggestion?.id else { throw JournalCloudError.conflict }
                proposalID = id
                recap = updated.recap(from: recap, session: session)
                recap.matches?.offers = [:]
                group = current
            }
        } else if approve {
            proposalID = UUID()
            recap.matches?.offers[token] = nil
        }
        recap.matches?.answers[route.answerKey] = .init(requestID: intent.id,
                                                       rowToken: approve ? token : nil, proposalID: proposalID)
    }
}
