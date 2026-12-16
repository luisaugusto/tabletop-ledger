import CloudKit
import CryptoKit
import Foundation

@MainActor final class CloudKitJournal: JournalCloud {
    private let containerID: String?
    private lazy var container = containerID.map { CKContainer(identifier: $0) }
    private static let recordType = "LedgerRecord"
    private static let versionFields = ["revision", "edit", "deleted"]

    init(containerID: String?) {
        self.containerID = containerID
    }

    func currentAccount() async throws -> String? {
        try await cloud { try await identity().map(accountKey) }
    }

    func versions(account: String) async throws -> [JournalRecordKey: JournalVersion] {
        try await cloud {
            let (database, zone, owner) = try await scope(account)
            do {
                try await ensureFence(in: database, zone: zone, owner: owner, account: account)
            } catch CKError.zoneNotFound {
                try await requireAccount(account)
                _ = try await database.save(CKRecordZone(zoneID: zone))
                try await ensureFence(in: database, zone: zone, owner: owner, account: account)
            }
            var versions: [JournalRecordKey: JournalVersion] = [:]
            var token: CKServerChangeToken?
            var more: Bool
            repeat {
                try await requireAccount(account)
                let (modifications, _, nextToken, moreComing) = try await database.recordZoneChanges(
                    inZoneWith: zone, since: token, desiredKeys: Self.versionFields, resultsLimit: 200
                )
                for (id, result) in modifications {
                    guard let key = JournalRecordKey(name: id.recordName) else { continue }
                    let record = try result.get().record
                    try validateOwner(of: record, in: zone, owner: owner)
                    let version = try Self.version(of: record)
                    versions[key] = max(versions[key] ?? version, version)
                }
                token = nextToken
                more = moreComing
            } while more
            try await requireAccount(account)
            return versions
        }
    }

    func read(_ key: JournalRecordKey, account: String) async throws -> JournalChange {
        try await cloud {
            let (database, zone, owner) = try await scope(account)
            let record = try await database.record(for: CKRecord.ID(recordName: key.name, zoneID: zone))
            try await requireAccount(account)
            try validateOwner(of: record, in: zone, owner: owner)
            return try Self.change(from: record, key: key)
        }
    }

    func write(_ change: JournalChange, replacing expected: JournalVersion?, account: String) async throws {
        try await cloud {
            let (database, zone, owner) = try await scope(account)
            let fenceID = fenceID(in: zone)
            let recordID = CKRecord.ID(recordName: change.key.name, zoneID: zone)
            let existing = try await database.records(for: [fenceID, recordID], desiredKeys: Self.versionFields)
            guard let fence = try existing[fenceID]?.get() else { throw JournalCloudError.conflict }
            try validateOwner(of: fence, in: zone, owner: owner)

            let record: CKRecord
            switch existing[recordID] {
            case .success(let found):
                try validateOwner(of: found, in: zone, owner: owner)
                guard try Self.version(of: found) == expected else { throw JournalCloudError.conflict }
                record = found
            case .failure(let error) where (error as? CKError)?.code == .unknownItem && expected == nil:
                record = CKRecord(recordType: Self.recordType, recordID: recordID)
            case .failure(let error): throw error
            case nil: throw JournalCloudError.conflict
            }

            let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staging) }
            try Self.encode(change, in: record, staging: staging)
            fence["edit"] = UUID().uuidString
            try await requireAccount(account)
            // The fence's server change tag must match in the same private zone for the entire write to succeed.
            try await save([fence, record], in: database)
            try await requireAccount(account)
        }
    }

    private func scope(_ account: String) async throws -> (CKDatabase, CKRecordZone.ID, CKRecord.ID) {
        let owner = try await requireAccount(account)
        guard let container else { throw JournalCloudError.signedOut }
        let zone = CKRecordZone.ID(zoneName: "TabletopLedger-\(account)", ownerName: CKCurrentUserDefaultName)
        return (container.privateCloudDatabase, zone, owner)
    }

    private func identity() async throws -> CKRecord.ID? {
        try Task.checkCancellation()
        guard let container else { return nil }
        switch try await container.accountStatus() {
        case .available: return try await container.userRecordID()
        case .noAccount, .restricted: return nil
        default: throw JournalCloudError.unavailable
        }
    }

    private func accountKey(_ id: CKRecord.ID) -> String {
        SHA256.hash(data: Data(id.recordName.utf8)).map { String(format: "%02x", Int($0)) }.joined()
    }

    @discardableResult private func requireAccount(_ account: String) async throws -> CKRecord.ID {
        guard let id = try await identity() else { throw JournalCloudError.signedOut }
        try Task.checkCancellation()
        guard accountKey(id) == account else { throw JournalCloudError.accountChanged }
        return id
    }

    private func fenceID(in zone: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "scope", zoneID: zone)
    }

    private func ensureFence(in database: CKDatabase, zone: CKRecordZone.ID, owner: CKRecord.ID, account: String) async throws {
        try await requireAccount(account)
        let id = fenceID(in: zone)
        do {
            try validateOwner(of: await database.record(for: id), in: zone, owner: owner)
        } catch CKError.unknownItem {
            let fence = CKRecord(recordType: Self.recordType, recordID: id)
            fence["edit"] = UUID().uuidString
            try await requireAccount(account)
            try await save([fence], in: database)
            try await requireAccount(account)
            try validateOwner(of: await database.record(for: id), in: zone, owner: owner)
        }
    }

    private func validateOwner(of record: CKRecord, in zone: CKRecordZone.ID, owner: CKRecord.ID) throws {
        guard record.recordType == Self.recordType else {
            throw JournalCloudError.diagnostic(.recordType)
        }
        try Self.validatePrivateRecordScope(recordZone: record.recordID.zoneID,
                                            expectedZone: zone,
                                            creatorName: record.creatorUserRecordID?.recordName,
                                            ownerName: owner.recordName)
    }

    // Called only on records from privateCloudDatabase. CloudKit may represent
    // the current user with its sentinel instead of their concrete user record ID.
    // Accept that sentinel only within the exact account-bound private zone.
    static func validatePrivateRecordScope(recordZone: CKRecordZone.ID, expectedZone: CKRecordZone.ID,
                                           creatorName: String?, ownerName: String) throws {
        let currentUserAlias = CKCurrentUserDefaultName
        guard recordZone.zoneName == expectedZone.zoneName,
              recordZone.ownerName == ownerName || recordZone.ownerName == currentUserAlias else {
            throw JournalCloudError.diagnostic(.recordScope)
        }
        guard let creatorName else {
            throw JournalCloudError.diagnostic(.creatorMissing)
        }
        guard creatorName == ownerName || creatorName == currentUserAlias else {
            throw JournalCloudError.diagnostic(.creatorMismatch)
        }
    }

    private func save(_ records: [CKRecord], in database: CKDatabase) async throws {
        let (results, _) = try await database.modifyRecords(saving: records, deleting: [],
                                                          savePolicy: .ifServerRecordUnchanged, atomically: true)
        for record in records {
            guard let result = results[record.recordID] else { throw JournalCloudError.conflict }
            _ = try result.get()
        }
    }

    static func version(of record: CKRecord) throws -> JournalVersion {
        guard let revision = record["revision"] as? Int64, revision > 0, revision < Int64.max,
              let edit = (record["edit"] as? String).flatMap(UUID.init(uuidString:)),
              let deleted = record["deleted"] as? Bool else { throw JournalCloudError.invalidRecord }
        return JournalVersion(revision: revision, edit: edit, deleted: deleted)
    }

    static func change(from record: CKRecord, key: JournalRecordKey) throws -> JournalChange {
        let version = try version(of: record)
        if version.deleted { return JournalChange(key: key, version: version, value: nil) }
        guard let asset = record["contents"] as? CKAsset, let url = asset.fileURL else {
            throw JournalCloudError.invalidRecord
        }
        if case .photo(let sessionID, let photoID) = key {
            let imageLimit = sessionID == photoID ? SessionPhoto.maxLegacyBytes : SessionPhoto.maxBytes
            let base64Limit = ((imageLimit + 2) / 3) * 4
            // Older writers escaped each "/" in Base64 as two bytes. Allow for that plus the record envelope.
            let assetLimit = 2 * base64Limit + 1_024
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let size, size <= assetLimit else { throw JournalCloudError.invalidRecord }
        }
        let value = try JSONDecoder().decode(JournalRecordValue.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        if case .photo(let sessionID, let photoID) = key {
            guard case .photo(let photo) = value, photo.id == photoID, photo.isValid(for: sessionID) else {
                throw JournalCloudError.invalidRecord
            }
        }
        return JournalChange(key: key, version: version, value: value)
    }

    static func encode(_ change: JournalChange, in record: CKRecord, staging: URL) throws {
        record["revision"] = NSNumber(value: change.version.revision)
        record["edit"] = change.version.edit.uuidString
        record["deleted"] = NSNumber(value: change.version.deleted)
        if let value = change.value {
            let encoder = JSONEncoder()
            switch (change.key, value) {
            case (.photo(let sessionID, let photoID), .photo(let photo)):
                guard photo.id == photoID, photo.isValid(for: sessionID) else { throw JournalCloudError.invalidRecord }
                encoder.outputFormatting = .withoutEscapingSlashes
            case (.session(let sessionID), .session(let session)):
                guard session.id == sessionID, session.photos.isEmpty else { throw JournalCloudError.invalidRecord }
            case (.profile, .player), (.player, .player), (.playerLink, .playerLink):
                break
            default:
                throw JournalCloudError.invalidRecord
            }
            try encoder.encode(value).write(to: staging, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            record["contents"] = CKAsset(fileURL: staging)
        } else {
            record["contents"] = nil
        }
    }

    private func cloud<T>(_ operation: () async throws -> T) async throws -> T {
        do { return try await operation() }
        catch let error as CKError { throw Self.translate(error) }
    }

    static func translate(_ error: CKError) -> JournalCloudError {
        switch error.code {
        case .notAuthenticated: .signedOut
        case .networkUnavailable, .networkFailure: .offline
        case .serverRecordChanged, .batchRequestFailed, .unknownItem, .zoneNotFound, .changeTokenExpired: .conflict
        case .partialFailure:
            error.partialErrorsByItemID?.values.compactMap { ($0 as? CKError).map(translate) }
                .first(where: { $0 != .conflict }) ?? .conflict
        default: .unavailable
        }
    }
}
