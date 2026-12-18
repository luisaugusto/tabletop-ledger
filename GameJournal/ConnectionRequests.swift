import CloudKit
import CryptoKit
import Foundation

/// The information both parties review. Use the published day (midnight UTC)
/// and the proposed row, never a search by display name.
struct ConnectionContext: Equatable {
    let game: String
    let day: Date
    let row: Int
    let player: SharedSessionRecap.PlayerScore
    let winnerCount: Int

    init?(_ recap: SharedSessionRecap) {
        guard let row = recap.proposal?.row, recap.players.indices.contains(row) else { return nil }
        game = recap.game
        day = recap.day
        self.row = row
        player = recap.players[row]
        winnerCount = recap.winnerCount
    }
}

/// The guest is read-only on the recap. A single creator-only mailbox holds
/// their latest intent for this nomination. No query, address book or push is
/// involved. The recipient key already binds the share and participant IDs.
struct ConnectionScope: Equatable {
    let container: String
    let owner: String
    let guest: String
    let proposal: UUID
    let recipient: String

    init?(container: String, owner: String, guest: String, proposal: UUID, recipient: String?) {
        guard let recipient, !recipient.isEmpty, owner != guest,
              ![owner, guest].contains(where: { $0.isEmpty || $0 == CKCurrentUserDefaultName }) else { return nil }
        self.container = container
        self.owner = owner
        self.guest = guest
        self.proposal = proposal
        self.recipient = recipient
    }

    private func digest(_ purpose: String) -> String {
        CloudKitSessionSharing.opaqueKey(["LedgerConnection-v1", purpose, container, owner, guest,
                                        proposal.uuidString, recipient])
    }

    var id: CKRecord.ID { CKRecord.ID(recordName: "request-" + digest("address")) }

    func receipt(for request: UUID, approved: Bool) -> String {
        digest((approved ? "approved-" : "closed-") + request.uuidString)
    }

    // Separate the record address and encryption key. The high-entropy
    // proposal and participant binding are available on the private share.
    private var key: SymmetricKey {
        SymmetricKey(data: SHA256.hash(data: Data(digest("intent").utf8)))
    }

    func seal(_ intent: GuestIntent) throws -> Data {
        try ChaChaPoly.seal(JSONEncoder().encode(intent), using: key).combined
    }

    func open(_ bytes: Data, creator: CKRecord.ID?, writer: CKRecord.ID?) throws -> GuestIntent {
        guard creator?.recordName == guest, writer == creator, bytes.count <= 1024 else {
            throw JournalCloudError.invalidRecord
        }
        let data = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: bytes), using: key)
        return try JSONDecoder().decode(GuestIntent.self, from: data)
    }
}

struct GuestIntent: Codable, Equatable {
    var request: UUID?
    var declinedOffer: UUID?

    func state(in scope: ConnectionScope, receipt: String?) -> GuestRequest.State {
        guard let request, receipt != scope.receipt(for: request, approved: false) else { return .available }
        return receipt == scope.receipt(for: request, approved: true) ? .connected : .pending
    }
}

struct GuestRequest: Identifiable, Equatable {
    enum State { case available, pending, connected }

    let id: String
    let root: CKRecord.ID
    let share: CKRecord.ID
    let scope: ConnectionScope
    let ownerName: String?
    let context: ConnectionContext
    let receipt: String?
    var intent: GuestIntent

    init?(session: ReceivedSession, container: String, account: CKRecord.ID, intent: GuestIntent) {
        guard let root = session.rootID, let share = session.shareID, root.zoneID == session.zone,
              share.zoneID == session.zone, session.recap.connectionOffer == nil,
              let proposal = session.connectionProposal, let context = ConnectionContext(session.recap),
              let scope = ConnectionScope(container: container, owner: session.zone.ownerName, guest: account.recordName,
                                          proposal: proposal.id, recipient: proposal.recipient) else { return nil }
        self.id = session.id
        self.root = root
        self.share = share
        self.scope = scope
        self.ownerName = session.senderName
        self.context = context
        self.receipt = session.recap.connectionReceipt
        self.intent = intent
    }

    var state: State { intent.state(in: scope, receipt: receipt) }

    func updatedIntent() -> GuestIntent {
        var next = intent
        next.request = state == .available ? UUID() : nil
        return next
    }

    func matches(_ session: ReceivedSession, account: CKRecord.ID) -> Bool {
        self == Self(session: session, container: scope.container, account: account, intent: intent)
    }
}

extension OwnerConnection {
    func scope(container: String, account: CKRecord.ID) throws -> ConnectionScope {
        guard let scope = ConnectionScope(container: container, owner: account.recordName, guest: recipient.recordName,
                                          proposal: nomination.id, recipient: nomination.recipient) else {
            throw JournalCloudError.invalidRecord
        }
        return scope
    }

    /// A forward marker always needs its own explicit answer. A crossed
    /// request is never evidence that the marker's participant accepted it.
    func resolving(_ intent: GuestIntent, in scope: ConnectionScope) -> Self {
        var link = self
        let status = intent.state(in: scope, receipt: nomination.receipt)
        if status != .available {
            link.guestRequest = intent.request
            if state == .available { link.state = status == .connected ? .connected : .requested }
        }
        if state == .pending, let offer = nomination.connection?.offer, intent.declinedOffer == offer.id {
            link.declined = true
        }
        return link
    }

    /// Existing links and forward offers take precedence. Break concurrent
    /// guest requests deterministically across recaps, including groups.
    static func superseded(_ links: [Self]) -> [Self] {
        let bound = links.filter { $0.state == .connected || $0.state == .pending }
        var players = Set(bound.map(\.playerID))
        var accounts = Set(bound.map(\.recipient))
        var closed = bound.filter { ($0.guestRequest != nil && $0.nomination.connection != nil) || $0.declined }
        for link in links.filter({ $0.state == .requested }).sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            if players.contains(link.playerID) || accounts.contains(link.recipient) {
                closed.append(link)
            } else {
                players.insert(link.playerID)
                accounts.insert(link.recipient)
            }
        }
        return closed
    }
}

extension CloudKitSessionSharing {
    private static let signalType = "LedgerConnectionSignal"

    private func intent(_ record: CKRecord?, scope: ConnectionScope) throws -> GuestIntent {
        guard let record else { return GuestIntent() }
        guard record.recordID == scope.id, record.recordType == Self.signalType,
              let bytes = record["sealedIntent"] as? Data else { throw JournalCloudError.invalidRecord }
        return try scope.open(bytes, creator: record.creatorUserRecordID, writer: record.lastModifiedUserRecordID)
    }

    func guestIntent(_ scope: ConnectionScope) async throws -> GuestIntent {
        do {
            let record = try await container.publicCloudDatabase.record(for: scope.id)
            return try intent(record, scope: scope)
        } catch CKError.unknownItem { return GuestIntent() }
    }

    /// Change-tag checked, including withdrawals. Never delete by ID: a
    /// second device might already have submitted a replacement request.
    func writeIntent(in scope: ConnectionScope, account: CKRecord.ID, replacing expected: GuestIntent?,
                     change: (inout GuestIntent) -> Void) async throws {
        guard scope.guest == account.recordName, scope.container == containerID else {
            throw JournalCloudError.accountChanged
        }
        let database = container.publicCloudDatabase
        let existing = try await recordIfPresent(scope.id, in: database)
        var next = try intent(existing, scope: scope)
        if let expected, expected != next { throw JournalCloudError.conflict }
        change(&next)
        let record = existing ?? CKRecord(recordType: Self.signalType, recordID: scope.id)
        record["sealedIntent"] = try scope.seal(next)
        try await requireAccount(account)
        _ = try await database.save(record)
        try await requireAccount(account)
    }

    func changeGuestRequest(_ expected: GuestRequest, in journal: JournalStore, account: CKRecord.ID,
                            requireUnconfirmed: Bool = false) async throws {
        try await requireAccount(account)
        let current = try await fetchAccepted(expected.root, shareID: expected.share, account: account)
        guard current.guestRequest == expected else { throw JournalCloudError.conflict }
        if expected.state == .available || requireUnconfirmed {
            let answers = try await choices(for: [current.id], account: account)
            let participation = SharedParticipation(id: current.id, recap: current.recap, answer: answers[current.id],
                                                    journal: journal.data, calendar: .current)
            if requireUnconfirmed {
                guard expected.state == .pending, participation?.choice?.included != true else {
                    throw JournalCloudError.conflict
                }
            } else if participation?.isCounted != true { throw JournalCloudError.conflict }
        }
        guard journal.error == nil, journal.syncAccount == nil || journal.syncAccount == Self.opaqueKey([account.recordName])
        else { throw JournalCloudError.accountChanged }
        try await writeIntent(in: expected.scope, account: account, replacing: expected.intent) { intent in
            intent = expected.updatedIntent()
        }
    }

    func requestCandidate(for session: ReceivedSession, account: CKRecord.ID) -> GuestRequest? {
        guard let request = GuestRequest(session: session, container: containerID, account: account, intent: GuestIntent()),
              session.zone.zoneName == Self.zonePrefix + Self.opaqueKey([containerID, session.zone.ownerName]),
              Self.receivedID(root: request.root, share: request.share, containerID: containerID, account: account) == session.id
        else { return nil }
        return request
    }

    /// Only the server's unknownItem means no request. A transient or
    /// malformed response must not make a pair eligible to connect again.
    private func signals(for scopes: [ConnectionScope], account: CKRecord.ID) async throws -> [CKRecord.ID: GuestIntent] {
        let ids = Array(Set(scopes.map { $0.id }))
        var result: [CKRecord.ID: GuestIntent] = [:]
        var records: [CKRecord.ID: Result<CKRecord, Error>] = [:]
        for start in stride(from: 0, to: ids.count, by: 200) {
            try await requireAccount(account)
            let batch = Array(ids[start...].prefix(200))
            records.merge(try await container.publicCloudDatabase.records(for: batch)) { _, next in next }
        }
        for scope in scopes {
            guard let record = records[scope.id] else { continue }
            do { result[scope.id] = try intent(record.get(), scope: scope) }
            catch CKError.unknownItem { result[scope.id] = GuestIntent() }
            catch { if SessionInbox.accountLost(error) { throw error } }
        }
        return result
    }

    /// Called only on freshly verified sessions. Cached rows retained after
    /// temporary share failures are deliberately excluded.
    func loadGuestRequests(_ candidates: [GuestRequest], account: CKRecord.ID) async throws -> [CKRecord.ID: GuestRequest] {
        let intents = try await signals(for: candidates.map { $0.scope }, account: account)
        var result: [CKRecord.ID: GuestRequest] = [:]
        for var request in candidates {
            guard let intent = intents[request.scope.id] else { continue }
            request.intent = intent
            result[request.root] = request
        }
        return result
    }

    /// Fetch guest signals only for nominations already authenticated against
    /// the owner's private source, live roster and accepted recap participant.
    func reconcileRequests(_ shares: OwnerInvitations, in journal: JournalStore,
                           account: CKRecord.ID) async throws -> OwnerInvitations {
        let links = shares.connections
        guard !links.isEmpty else { return shares }
        let scopes = try links.map { try $0.scope(container: containerID, account: account) }
        let intents = try await signals(for: scopes, account: account)
        var result = try shares.resolving(intents, container: containerID, account: account)

        // Retire crossed requests even if the winning offer is later
        // cancelled. Never infer acceptance from a competing request.
        for link in OwnerConnection.superseded(result.connections) {
            let saved = try await updateConnection(link, groupSource: result.groupSource(for: link),
                                                   in: journal, account: account,
                                                   approve: link.state == .requested ? false : nil, settling: true)
            try result.retire(link, saving: saved)
        }
        try await requireAccount(account)
        return result
    }

    /// The change tag of one private sibling serializes consent across
    /// sessions. Two owner devices cannot simultaneously grant the same
    /// player or guest on different recap roots.
    func connectionRevision(account: CKRecord.ID) async throws -> CKRecord {
        let id = CKRecord.ID(recordName: "connection-revision", zoneID: ownerZone(account))
        let current = try await recordIfPresent(id, in: container.privateCloudDatabase)
        let record = current ?? CKRecord(recordType: Self.signalType, recordID: id)
        guard record.recordType == Self.signalType, record.share == nil, record.parent == nil else {
            throw JournalCloudError.invalidRecord
        }
        if current != nil { try validateOwner(of: record, account: account) }
        record["sealedIntent"] = Data(UUID().uuidString.utf8)
        return record
    }
}

extension CloudKitSessionSharing.OwnerInvitations {
    func resolving(_ intents: [CKRecord.ID: GuestIntent], container: String, account: CKRecord.ID) throws -> Self {
        // An unreadable signal must block conflicting actions in either
        // collection, including a second invitation on the same session.
        let unverified = try connections.filter { link in
            let scope = try link.scope(container: container, account: account)
            return intents[scope.id] == nil
        }
        let players = Set(unverified.map(\.playerID))
        let recipients = Set(unverified.map(\.recipient))
        func resolve(_ share: OwnedSessionShare) throws -> OwnedSessionShare {
            var result = share
            result.connections = try share.connections.compactMap { link in
                let scope = try link.scope(container: container, account: account)
                guard !players.contains(link.playerID), !recipients.contains(link.recipient),
                      let intent = intents[scope.id] else { return nil }
                return link.resolving(intent, in: scope)
            }
            return result
        }
        var result = self
        result.legacy = try legacy.mapValues(resolve)
        result.groups = try groups.mapValues(resolve)
        return result
    }

    mutating func retire(_ link: OwnerConnection, saving nomination: SessionShareDraft.Nomination) throws {
        guard var share = self[link] else { throw JournalCloudError.conflict }
        if let guestID = link.guestID {
            guard let guest = share.group?.guests.first(where: { $0.id == guestID }) else {
                throw JournalCloudError.conflict
            }
            try share.group?.setConnection(nomination, for: guest)
        }
        share.connections.removeAll { $0.id == link.id }
        if nomination.connection != nil {
            var kept = link
            kept.guestRequest = nil
            kept.nomination = nomination
            share.connections.append(kept)
        }
        self[link] = share
    }
}
