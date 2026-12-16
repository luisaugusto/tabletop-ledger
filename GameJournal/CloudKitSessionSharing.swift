import CloudKit
import CryptoKit
import Foundation

struct ReceivedSession: Identifiable, Equatable {
    let id: String
    let zone: CKRecordZone.ID
    let recap: SharedSessionRecap

    init(id: String, zone: CKRecordZone.ID, recap: SharedSessionRecap, recipientKey: String? = nil) {
        self.id = id
        self.zone = zone
        var visible = recap
        if recipientKey == nil || recipientKey != recap.proposal?.recipient { visible.proposal = nil }
        self.recap = visible
    }
}

struct SessionShareDraft {
    /// Private source metadata. Bind the row once, after Apple's sheet chooses
    /// the recipient. Never transfer it to a later viewer or a replacement row.
    struct Nomination: Codable, Equatable {
        let id: UUID
        let entryID: UUID
        let playerID: UUID
        var recipient: String?

        func bound(to invitees: [String]) -> Self? {
            if let recipient { return invitees.contains(recipient) ? self : nil }
            guard invitees.count == 1 else { return nil }
            var result = self
            result.recipient = invitees[0]
            return result
        }
    }

    struct Source: Codable {
        let version: JournalVersion?
        let date: Date

        // Older stamps omitted this field. A nil value within the map is a
        // participating player with no version yet (such as the default Me).
        let playerVersions: [String: JournalVersion?]?
        let nomination: Nomination?

        func canReplace(_ previous: Source) -> Bool {
            if let prior = previous.version {
                guard let version, version >= prior else { return false }
            }
            guard let previousPlayers = previous.playerVersions else { return true }
            guard let playerVersions else { return false }
            // An edit may remove players, but must not roll back a retained name.
            for (key, prior) in previousPlayers {
                guard let prior, let current = playerVersions[key] else { continue }
                guard let current, current >= prior else { return false }
            }
            return true
        }

        func isNewer(than previous: Source) -> Bool {
            let changed = version != previous.version || playerVersions != previous.playerVersions ||
                nomination != previous.nomination
            return changed && canReplace(previous)
        }
    }

    let sessionID: UUID
    let recap: SharedSessionRecap
    let source: Source

    @MainActor init(session: GameSession, journal: JournalStore, keepingDay: Date? = nil,
                    nomination: Nomination? = nil) {
        sessionID = session.id
        let profileID = journal.me.id
        var playerVersions: [String: JournalVersion?] = [:]
        for entry in session.entries {
            let key: JournalRecordKey = entry.playerID == profileID ? .profile : .player(entry.playerID)
            playerVersions.updateValue(journal.version(for: key), forKey: key.name)
        }
        var recap = SharedSessionRecap(session: session, playerName: journal.name, keepingDay: keepingDay)
        var selection: Nomination?
        if let nomination, nomination.playerID != profileID,
           let row = session.entries.firstIndex(where: { $0.id == nomination.entryID && $0.playerID == nomination.playerID }) {
            selection = nomination
            if let recipient = nomination.recipient {
                recap.proposal = .init(id: nomination.id, row: row, recipient: recipient)
            }
        }
        source = Source(version: journal.version(for: .session(session.id)), date: session.date,
                        playerVersions: playerVersions, nomination: selection)
        self.recap = recap
    }
}

@MainActor protocol ParticipationStorage {
    func choices(for ids: Set<String>, account: CKRecord.ID) async throws -> [String: ParticipationChoice]
    func saveChoice(_ choice: ParticipationChoice, for id: String, replacing previous: ParticipationChoice?,
                    account: CKRecord.ID) async throws
}

@MainActor final class CloudKitSessionSharing: ParticipationStorage {
    static let title = "Tabletop Ledger session"
    static let shareType = "app.luis.GameJournal.shared-session"
    static let zonePrefix = "LedgerSessionShares-"
    static let recapType = "LedgerSharedRecap"
    static let recapField = "recap"

    private static let choiceType = "LedgerSharedParticipation"
    private static let sourceType = "LedgerSharedRecapSource"
    private static let sourceField = "source"
    private let containerID: String
    lazy var container = CKContainer(identifier: containerID)

    init(containerID: String) { self.containerID = containerID }

    func account() async throws -> CKRecord.ID {
        try Task.checkCancellation()
        return try await container.userRecordID()
    }

    func requireAccount(_ expected: CKRecord.ID) async throws {
        guard try await account() == expected else { throw JournalCloudError.accountChanged }
        try Task.checkCancellation()
    }

    func existingShare(for sessionID: UUID, account: CKRecord.ID) async throws -> CKShare? {
        let database = container.privateCloudDatabase
        let root = try await recordIfPresent(rootID(sessionID, account: account), in: database)
        guard let root, let reference = root.share else { return nil }
        try validateOwner(of: root, account: account)
        let share = try await database.record(for: reference.recordID)
        try await requireAccount(account)
        return try Self.privateShare(share)
    }

    func prepare(_ draft: SessionShareDraft, account: CKRecord.ID) async throws -> CKShare {
        // The activity controller can ask again after a failed or interrupted preparation.
        for attempt in 0..<3 {
            do { return try await prepareOnce(draft, account: account) }
            catch where attempt < 2 && Self.isConflict(error) { continue }
        }
        throw JournalCloudError.conflict
    }

    private func prepareOnce(_ draft: SessionShareDraft, account: CKRecord.ID) async throws -> CKShare {
        let database = container.privateCloudDatabase
        let zone = ownerZone(account)
        try await requireAccount(account)
        do { _ = try await database.recordZone(for: zone) }
        catch CKError.zoneNotFound {
            try await requireAccount(account)
            _ = try await database.save(CKRecordZone(zoneID: zone))
        }

        let id = rootID(draft.sessionID, account: account)
        let sourceID = sourceID(for: id)
        let existingRoot = try await recordIfPresent(id, in: database)
        let existingSource = try await recordIfPresent(sourceID, in: database)
        if let existingRoot { try validateOwner(of: existingRoot, account: account) }
        if let existingSource { try validateOwner(of: existingSource, account: account) }
        if let existingSource, try !draft.source.canReplace(source(from: existingSource)) {
            throw JournalCloudError.conflict
        }

        let root = existingRoot ?? CKRecord(recordType: Self.recapType, recordID: id)
        let source = existingSource ?? CKRecord(recordType: Self.sourceType, recordID: sourceID)
        try encode(draft.source, into: source)
        let share: CKShare
        if let reference = root.share {
            share = try Self.privateShare(await database.record(for: reference.recordID))
            if Self.hasInvitees(share) {
                guard try Self.recap(from: root) == draft.recap else { throw JournalCloudError.conflict }
                try await requireAccount(account)
                return share
            }
        } else {
            share = Self.makeShare(root: root)
        }
        try Self.encode(draft.recap, into: root)
        try await requireAccount(account)
        let saved = try await modify([root, source, share], in: database)
        try await requireAccount(account)
        guard let savedShare = saved[share.recordID] as? CKShare else { throw JournalCloudError.invalidRecord }
        return try Self.privateShare(savedShare)
    }

    func reconcileOwned(in journal: JournalStore, account: CKRecord.ID) async throws -> [UUID: SharedSessionRecap] {
        let database = container.privateCloudDatabase
        guard journal.error == nil else { return [:] }
        let records: [String: CKRecord]
        do { records = try await self.records(in: ownerZone(account), database: database) }
        catch where Self.accessLost(error) { return [:] }

        for key in journal.syncKeys {
            guard case .session(let id) = key, journal.version(for: key)?.deleted == true else { continue }
            let rootID = rootID(id, account: account)
            guard let root = records[rootID.recordName] else { continue }
            try validateOwner(of: root, account: account)
            let sourceID = sourceID(for: rootID)
            let deletes = records[sourceID.recordName] == nil ? [rootID] : [rootID, sourceID]
            try await requireAccount(account)
            // Deleting the hierarchy root stops its CloudKit share as well.
            _ = try await modify([], deleting: deletes, in: database)
        }

        var owned: [UUID: SharedSessionRecap] = [:]
        let roots = journal.data.sessions.compactMap { session -> (UUID, CKRecord, CKRecord.ID)? in
            guard let root = records[rootID(session.id, account: account).recordName], let share = root.share else { return nil }
            return (session.id, root, share.recordID)
        }
        guard !roots.isEmpty else { return owned }
        let shares = try await database.records(for: roots.map { $0.2 })
        for (id, root, shareID) in roots {
            guard let shareRecord = try? shares[shareID]?.get(),
                  let share = try? Self.privateShare(shareRecord), Self.hasInvitees(share),
                  let recap = try? Self.recap(from: root) else { continue }
            try validateOwner(of: root, account: account)
            owned[id] = recap
            guard let session = journal.data.sessions.first(where: { $0.id == id }),
                  let stamp = records[sourceID(for: root.recordID).recordName] else { continue }
            try validateOwner(of: stamp, account: account)
            let previous = try source(from: stamp)
            let invitees = share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
            let keys = invitees.map { Self.recipientKey(shareID: shareID, participantID: $0.participantID) }
            let draft = SessionShareDraft(session: session, journal: journal,
                                          keepingDay: previous.date == session.date ? recap.day : nil,
                                          nomination: previous.nomination?.bound(to: keys))
            guard draft.source.isNewer(than: previous) else { continue }
            do {
                try encode(draft.source, into: stamp)
                let toSave: [CKRecord]
                if draft.recap != recap {
                    try Self.encode(draft.recap, into: root)
                    toSave = [root, stamp]
                } else {
                    toSave = [stamp]
                }
                try await requireAccount(account)
                _ = try await modify(toSave, in: database)
                owned[id] = draft.recap
            } catch where Self.isConflict(error) {
                // A concurrent owner edit or revocation wins this attempt. The next refresh reads it.
                continue
            }
        }
        try await requireAccount(account)
        return owned
    }

    func received(previous: [ReceivedSession], account: CKRecord.ID) async throws -> [ReceivedSession] {
        let database = container.sharedCloudDatabase
        let zones = try await database.allRecordZones().map(\.zoneID).filter { $0.zoneName.hasPrefix(Self.zonePrefix) }
        var received: [ReceivedSession] = []
        for zone in zones {
            do {
                let records = try await self.records(in: zone, database: database)
                let roots = records.values.filter { $0.recordType == Self.recapType && $0.share != nil }
                // CloudKit can omit CKShare records from zone changes. Verify the
                // current participant on the share before exposing any proposal.
                let ids = roots.compactMap { root -> CKRecord.ID? in
                    guard let id = root.share?.recordID, records[id.recordName] == nil,
                          (try? Self.recap(from: root))?.proposal != nil else { return nil }
                    return id
                }
                var shares: [CKRecord.ID: Result<CKRecord, Error>] = [:]
                for start in stride(from: 0, to: ids.count, by: 200) {
                    let batch = Array(ids[start...].prefix(200))
                    shares.merge(try await database.records(for: batch)) { _, new in new }
                }
                var visible: [ReceivedSession] = []
                for root in roots {
                    guard let id = root.share?.recordID else { continue }
                    let share: CKRecord?
                    do { share = try records[id.recordName] ?? shares[id]?.get() }
                    catch where Self.accessLost(error) { continue }
                    if let session = try? receivedSession(from: root, share: share, account: account) {
                        visible.append(session)
                    }
                }
                received += visible
            } catch where Self.accessLost(error) {
                continue
            } catch {
                // A temporary failure in one zone must not resurrect shares removed in other zones.
                received += previous.filter { $0.zone == zone }
            }
        }
        try await requireAccount(account)
        return received
    }

    func accept(_ metadata: CKShare.Metadata, account: CKRecord.ID) async throws -> ReceivedSession {
        guard metadata.containerIdentifier == containerID, metadata.share.publicPermission == .none,
              metadata.participantRole == .privateUser, metadata.participantPermission == .readOnly,
              let rootID = metadata.hierarchicalRootRecordID, Self.isRecapID(rootID) else {
            throw JournalCloudError.invalidRecord
        }

        try await requireAccount(account)
        if metadata.participantStatus == .pending {
            do { _ = try await container.accept(metadata) }
            catch {
                // Acceptance may have succeeded before an interrupted response or a repeat tap.
                return try await fetchAccepted(rootID, shareID: metadata.share.recordID, account: account)
            }
        } else if metadata.participantStatus != .accepted {
            throw JournalCloudError.invalidRecord
        }

        for attempt in 0..<3 {
            do { return try await fetchAccepted(rootID, shareID: metadata.share.recordID, account: account) }
            catch where attempt < 2 && Self.accessLost(error) { try await Task.sleep(for: .seconds(1)) }
        }
        throw JournalCloudError.unavailable
    }

    private func fetchAccepted(_ id: CKRecord.ID, shareID: CKRecord.ID, account: CKRecord.ID) async throws -> ReceivedSession {
        let database = container.sharedCloudDatabase
        let root = try await database.record(for: id)
        guard root.share?.recordID == shareID else { throw JournalCloudError.invalidRecord }
        let share = try Self.recap(from: root).proposal == nil ? nil : try await database.record(for: shareID)
        try await requireAccount(account)
        return try receivedSession(from: root, share: share, account: account)
    }

    static func recipientKey(shareID: CKRecord.ID, participantID: String) -> String {
        opaqueKey([shareID.recordName, participantID])
    }

    private func receivedSession(from root: CKRecord, share: CKRecord?, account: CKRecord.ID) throws -> ReceivedSession {
        guard let shareID = root.share?.recordID, shareID.zoneID == root.recordID.zoneID else {
            throw JournalCloudError.invalidRecord
        }
        let id = Self.opaqueKey([containerID, account.recordName, shareID.zoneID.ownerName,
                                 shareID.zoneID.zoneName, shareID.recordName])
        let recap = try Self.recap(from: root)
        var recipientKey: String?
        if recap.proposal != nil {
            guard let share, share.recordID == shareID,
                  let viewer = try Self.privateShare(share).currentUserParticipant,
                  viewer.role == .privateUser, viewer.permission == .readOnly, viewer.acceptanceStatus == .accepted else {
                throw JournalCloudError.invalidRecord
            }
            recipientKey = Self.recipientKey(shareID: shareID, participantID: viewer.participantID)
        }
        return ReceivedSession(id: id, zone: root.recordID.zoneID, recap: recap, recipientKey: recipientKey)
    }

    // One private, unshared record per account-scoped share ID. Read by ID in
    // the default zone so the choice follows the viewer even with journal sync off.
    private func choiceID(_ id: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "participation-\(id)")
    }

    static func choice(from record: CKRecord) throws -> ParticipationChoice {
        guard record.recordType == choiceType, record.parent == nil, record.share == nil,
              let payload = record["choice"] as? Data else { throw JournalCloudError.invalidRecord }
        return try JSONDecoder().decode(ParticipationChoice.self, from: payload)
    }

    func choices(for ids: Set<String>, account: CKRecord.ID) async throws -> [String: ParticipationChoice] {
        let database = container.privateCloudDatabase
        var choices: [String: ParticipationChoice] = [:]
        var remaining = ids[...]
        while !remaining.isEmpty {
            try await requireAccount(account)
            let batch = remaining.prefix(200)
            let records = try await database.records(for: batch.map(choiceID))
            for id in batch {
                guard let result = records[choiceID(id)] else { throw JournalCloudError.unavailable }
                do { choices[id] = try Self.choice(from: result.get()) }
                catch CKError.unknownItem { continue }
            }
            remaining = remaining.dropFirst(batch.count)
        }
        try await requireAccount(account)
        return choices
    }

    func saveChoice(_ choice: ParticipationChoice, for id: String, replacing previous: ParticipationChoice?,
                    account: CKRecord.ID) async throws {
        try await requireAccount(account)
        let database = container.privateCloudDatabase
        let existing = try await recordIfPresent(choiceID(id), in: database)
        let current = try existing.map(Self.choice(from:))
        if current == choice { return }
        guard current == previous else { throw JournalCloudError.conflict }
        let record = existing ?? CKRecord(recordType: Self.choiceType, recordID: choiceID(id))
        record["choice"] = try JSONEncoder().encode(choice)
        try await requireAccount(account)
        _ = try await database.save(record)
        try await requireAccount(account)
    }

    static func makeShare(root: CKRecord) -> CKShare {
        let share = CKShare(rootRecord: root)
        share.publicPermission = .none
        share[CKShare.SystemFieldKey.title] = title
        share[CKShare.SystemFieldKey.shareType] = shareType
        return share
    }

    static func hasInvitees(_ share: CKShare) -> Bool {
        share.participants.contains { $0.role != .owner && $0.acceptanceStatus != .removed }
    }

    static func privateShare(_ record: CKRecord) throws -> CKShare {
        guard let share = record as? CKShare, share.publicPermission == .none,
              share.participants.allSatisfy({ $0.role == .owner || $0.acceptanceStatus == .removed || $0.permission == .readOnly }) else {
            throw JournalCloudError.invalidRecord
        }
        return share
    }

    static func encode(_ recap: SharedSessionRecap, into root: CKRecord) throws {
        guard root.recordType == recapType, isRecapID(root.recordID), root.parent == nil,
              root.allKeys().allSatisfy({ $0 == recapField }) else { throw JournalCloudError.invalidRecord }
        root[recapField] = try JSONEncoder().encode(recap)
    }

    static func recap(from root: CKRecord) throws -> SharedSessionRecap {
        guard root.recordType == recapType, isRecapID(root.recordID), root.parent == nil,
              root.allKeys() == [recapField], let payload = root[recapField] as? Data else {
            throw JournalCloudError.invalidRecord
        }
        return try JSONDecoder().decode(SharedSessionRecap.self, from: payload)
    }

    private static func isRecapID(_ id: CKRecord.ID) -> Bool {
        id.zoneID.zoneName.hasPrefix(zonePrefix) && id.recordName.hasPrefix("recap-")
    }

    private func rootID(_ sessionID: UUID, account: CKRecord.ID) -> CKRecord.ID {
        let name = Self.opaqueKey([containerID, account.recordName, sessionID.uuidString])
        return CKRecord.ID(recordName: "recap-\(name)", zoneID: ownerZone(account))
    }

    private func ownerZone(_ account: CKRecord.ID) -> CKRecordZone.ID {
        let key = Self.opaqueKey([containerID, account.recordName])
        return CKRecordZone.ID(zoneName: "\(Self.zonePrefix)\(key)", ownerName: CKCurrentUserDefaultName)
    }

    private func sourceID(for rootID: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "source-\(rootID.recordName)", zoneID: rootID.zoneID)
    }

    private static func opaqueKey(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", Int($0)) }.joined()
    }

    private func source(from record: CKRecord) throws -> SessionShareDraft.Source {
        guard record.recordType == Self.sourceType, record.parent == nil, record.share == nil,
              let value = record[Self.sourceField] as? Data else { throw JournalCloudError.invalidRecord }
        return try JSONDecoder().decode(SessionShareDraft.Source.self, from: value)
    }

    private func encode(_ source: SessionShareDraft.Source, into record: CKRecord) throws {
        guard record.recordType == Self.sourceType, record.parent == nil, record.share == nil else {
            throw JournalCloudError.invalidRecord
        }
        // This is a sibling in the owner's private database with no parent or share reference.
        record[Self.sourceField] = try JSONEncoder().encode(source)
    }

    private func validateOwner(of record: CKRecord, account: CKRecord.ID) throws {
        try CloudKitJournal.validatePrivateRecordScope(recordZone: record.recordID.zoneID, expectedZone: ownerZone(account),
                                                       creatorName: record.creatorUserRecordID?.recordName,
                                                       ownerName: account.recordName)
    }

    private func recordIfPresent(_ id: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord? {
        do { return try await database.record(for: id) }
        catch CKError.unknownItem { return nil }
        catch CKError.zoneNotFound { return nil }
    }

    private func records(in zone: CKRecordZone.ID, database: CKDatabase) async throws -> [String: CKRecord] {
        var records: [String: CKRecord] = [:]
        var token: CKServerChangeToken?
        var more: Bool
        repeat {
            try Task.checkCancellation()
            let (changes, deletions, nextToken, moreComing) = try await database.recordZoneChanges(
                inZoneWith: zone, since: token, resultsLimit: 200
            )
            for (id, result) in changes {
                do { records[id.recordName] = try result.get().record }
                catch where Self.accessLost(error) { records[id.recordName] = nil }
            }
            for deletion in deletions { records[deletion.recordID.recordName] = nil }
            token = nextToken
            more = moreComing
        } while more
        return records
    }

    private func modify(_ saving: [CKRecord], deleting: [CKRecord.ID] = [], in database: CKDatabase) async throws -> [CKRecord.ID: CKRecord] {
        let (saved, deleted) = try await database.modifyRecords(saving: saving, deleting: deleting,
                                                              savePolicy: .ifServerRecordUnchanged, atomically: true)
        var records: [CKRecord.ID: CKRecord] = [:]
        for record in saving {
            guard let result = saved[record.recordID] else { throw JournalCloudError.conflict }
            records[record.recordID] = try result.get()
        }
        for id in deleting {
            guard let result = deleted[id] else { throw JournalCloudError.conflict }
            try result.get()
        }
        return records
    }

    static func accessLost(_ error: Error) -> Bool {
        switch (error as? CKError)?.code {
        case .unknownItem, .zoneNotFound, .userDeletedZone, .permissionFailure: return true
        case .partialFailure:
            guard let errors = (error as? CKError)?.partialErrorsByItemID, !errors.isEmpty else { return false }
            return errors.values.allSatisfy(accessLost)
        default: return false
        }
    }

    private static func isConflict(_ error: Error) -> Bool {
        switch (error as? CKError)?.code {
        case .serverRecordChanged, .batchRequestFailed: return true
        case .partialFailure:
            return (error as? CKError)?.partialErrorsByItemID?.values.contains(where: isConflict) == true
        default: return false
        }
    }
}
