import Foundation
import Observation

enum JournalRecordKey: Hashable {
    case profile, player(UUID), session(UUID), photo(sessionID: UUID, photoID: UUID)
    case playerLink(String)

    var name: String {
        switch self {
        case .profile: "profile"
        case .playerLink(let key): "playerLink-\(key)"
        case .player(let id): "player-\(id.uuidString)"
        case .session(let id): "session-\(id.uuidString)"
        case .photo(let sessionID, let photoID): "photo-\(sessionID.uuidString).\(photoID.uuidString)"
        }
    }

    var isPhoto: Bool {
        if case .photo = self { true } else { false }
    }

    init?(name: String) {
        if name == "profile" { self = .profile; return }
        if name.hasPrefix("playerLink-") {
            let key = name.dropFirst("playerLink-".count)
            guard key.count == 64, key.allSatisfy(\.isHexDigit) else { return nil }
            self = .playerLink(String(key))
            return
        }
        if name.hasPrefix("photo-") {
            let ids = name.dropFirst("photo-".count).split(separator: ".", omittingEmptySubsequences: false)
            guard ids.count == 2, let sessionID = UUID(uuidString: String(ids[0])),
                  let photoID = UUID(uuidString: String(ids[1])) else { return nil }
            self = .photo(sessionID: sessionID, photoID: photoID)
            return
        }
        let parts = name.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "player": self = .player(id)
        case "session": self = .session(id)
        default: return nil
        }
    }
}

enum JournalRecordValue: Codable, Equatable {
    case player(Player)
    // An unlink is a newer, empty value. Permanent deletion would prevent relinking.
    case playerLink(UUID?)
    case session(GameSession)
    case photo(SessionPhoto)

    // Each device keeps its existing Me UUID. Only session entries on the wire use this ID.
    static let profileID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}

struct JournalChange: Equatable {
    let key: JournalRecordKey
    let version: JournalVersion
    let value: JournalRecordValue?
}

enum JournalSyncDiagnostic: String {
    // These labels are safe to screenshot: no record, account, or server payload.
    case recordType = "CK-RECORD-TYPE"
    case recordScope = "CK-RECORD-SCOPE"
    case creatorMissing = "CK-CREATOR-MISSING"
    case creatorMismatch = "CK-CREATOR-MISMATCH"
    case invalidRecord = "CK-INVALID-RECORD"
    case conflict = "CK-CONFLICT"
    case unavailable = "CK-UNAVAILABLE"
    case unexpected = "SYNC-UNEXPECTED"
}

enum JournalSyncStep: String {
    case verifyAccount = "verify_account"
    case enableSync = "enable_sync"
    case listChanges = "list_changes"
    case readRecord = "read_record"
    case applyChanges = "apply_changes"
    case writeRecord = "write_record"
}

enum JournalCloudError: LocalizedError, Equatable {
    case signedOut, accountChanged, offline, unavailable, conflict, invalidRecord
    case diagnostic(JournalSyncDiagnostic)

    var errorDescription: String? {
        switch self {
        case .signedOut: "Sign in to iCloud in Settings and try again."
        case .accountChanged: "The Apple Account changed. Check iCloud in Settings and try again."
        case .offline: "Check your connection and try again."
        case .unavailable, .conflict, .invalidRecord, .diagnostic: "iCloud Sync is temporarily unavailable. Try again later."
        }
    }
}

@MainActor protocol JournalCloud {
    func currentAccount() async throws -> String?
    func versions(account: String) async throws -> [JournalRecordKey: JournalVersion]
    func read(_ key: JournalRecordKey, account: String) async throws -> JournalChange
    func write(_ change: JournalChange, replacing: JournalVersion?, account: String) async throws
}

enum JournalSyncStatus: Equatable {
    case off, syncing, upToDate, offline, signedOut, accountChanged, photoLimit, unavailable

    func title(device: String) -> String {
        switch self {
        case .off: "Stored on this \(device)"
        case .syncing: "Syncing your journal"
        case .upToDate: "Up to date"
        case .offline: "Waiting for a connection"
        case .signedOut: "iCloud sign-in needed"
        case .accountChanged: "Apple Account changed"
        case .photoLimit: "Session photo limit reached"
        case .unavailable: "iCloud Sync unavailable"
        }
    }

    var detail: String {
        switch self {
        case .off: "Use your journal across devices signed in to the same Apple Account."
        case .syncing: "You can keep logging games while your journal syncs."
        case .upToDate: "Your journal is in sync across your devices."
        case .offline: "Keep logging on this device. Sync resumes when you’re back online."
        case .signedOut: "Keep logging on this device. To turn on sync, sign in to iCloud in Settings."
        case .accountChanged: "Sync is paused. Your journal stays on this device. Return to the previous Apple Account to resume sync."
        case .photoLimit: "Photos added on different devices exceed the \(SessionPhoto.limit)-photo limit for a session. Each device keeps its photos. Remove an attachment from that session to resume sync."
        case .unavailable: "Keep logging on this device. Sync will try again while the app is open."
        }
    }

    var icon: String {
        switch self {
        case .off: "icloud"
        case .syncing: "arrow.clockwise"
        case .upToDate: "checkmark.icloud"
        case .offline: "wifi.slash"
        case .signedOut, .accountChanged, .photoLimit, .unavailable: "exclamationmark.icloud"
        }
    }

    var isPaused: Bool { self == .signedOut || self == .accountChanged }
}

@MainActor @Observable final class JournalSync {
    private(set) var status: JournalSyncStatus
    private(set) var isConfirmingAccount = false
    // Settings stays off after a failed check. Keep the reason for the first-save recovery message.
    private(set) var accountCheck: Result<String, JournalCloudError>?
    var verifiedAccount: String? { try? accountCheck?.get() }
    private var lastDiagnostic: JournalSyncDiagnostic?

    var previewDiagnostic: JournalSyncDiagnostic? {
        status == .unavailable ? lastDiagnostic : nil
    }

    static func showsPreviewDiagnostics(bundleID: String?) -> Bool {
        bundleID == "app.luis.GameJournal.preview"
    }
    private let store: JournalStore
    private let cloud: any JournalCloud
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var checksAccount = false
    @ObservationIgnored private var syncedRevision: Int?
    @ObservationIgnored private var reportedFailure = false

    init(store: JournalStore, cloud: any JournalCloud) {
        self.store = store
        self.cloud = cloud
        status = store.syncEnabled ? .syncing : .off
    }

    var canChange: Bool { store.error == nil && !status.isPaused && !isConfirmingAccount }
    var showsTurnOff: Bool { store.syncEnabled && !status.isPaused }

    func refresh(checkAccount: Bool = false) async {
        checksAccount = checksAccount || checkAccount
        guard store.error == nil, !isConfirmingAccount, store.syncEnabled || checksAccount else { return }
        if worker == nil {
            let generation = self.generation
            worker = Task { [weak self] in
                guard let self else { return }
                await reconcile()
                if self.generation == generation { worker = nil }
            }
        }
        await worker?.value
    }

    func accountChanged() async {
        stopWork()
        accountCheck = nil
        status = store.syncEnabled ? .syncing : .off
        await refresh()
    }

    func turnOn(expectedAccount: String?) async throws {
        guard !store.syncEnabled else { return }
        guard canChange else {
            // The account can become unavailable while a confirmation is on screen.
            if case .failure(let error) = accountCheck { throw error }
            return
        }
        stopWork()
        checksAccount = true
        isConfirmingAccount = true
        defer { isConfirmingAccount = false }
        let attempt = generation
        var step = JournalSyncStep.verifyAccount
        do {
            let account = try await verifyAccount()
            try Task.checkCancellation()
            guard generation == attempt else { throw JournalCloudError.accountChanged }
            accountCheck = .success(account)
            if let expectedAccount, expectedAccount != account { throw JournalCloudError.accountChanged }
            step = .enableSync
            try store.enableSync(account: account)
            status = .syncing
        } catch {
            if generation == attempt { report(error, step: step) }
            throw error
        }
    }

    func turnOff() throws {
        guard canChange, showsTurnOff else { return }
        try store.disableSync()
        stopWork()
        status = .off
    }

    private func stopWork() {
        reportedFailure = false
        generation += 1
        worker?.cancel()
        worker = nil
    }

    private func verifyAccount() async throws -> String {
        let account = try await cloud.currentAccount()
        try Task.checkCancellation()
        guard let account else { throw JournalCloudError.signedOut }
        if let bound = store.syncAccount, bound != account { throw JournalCloudError.accountChanged }
        return account
    }

    private func reconcile() async {
        var step = JournalSyncStep.verifyAccount
        do {
            let account = try await verifyAccount()
            accountCheck = .success(account)
            guard store.syncEnabled else { status = .off; return }
            if status != .upToDate || syncedRevision != store.localRevision { status = .syncing }
            repeat {
                let revision = store.localRevision
                for attempt in 0..<3 {
                    do {
                        try await exchange(account: account, step: &step)
                        break
                    } catch JournalCloudError.conflict where attempt < 2 {
                        try Task.checkCancellation()
                    }
                }
                syncedRevision = revision
            } while syncedRevision != store.localRevision
            status = .upToDate
            reportedFailure = false
        } catch {
            if !Task.isCancelled { report(error, step: step) }
        }
    }

    private func exchange(account: String, step: inout JournalSyncStep) async throws {
        step = .listChanges
        var remote = try await cloud.versions(account: account)
        try Task.checkCancellation()
        do {
            let incoming = try await readChanges(account: account, remote: &remote, step: &step)
            step = .verifyAccount
            guard try await verifyAccount() == account else { throw JournalCloudError.accountChanged }
            step = .applyChanges
            if !incoming.isEmpty { status = .syncing }
            try store.merge(incoming)
        } catch SessionPhotoError.limit {
            // Either device can resolve an over-capacity merge by removing photos.
            // Send those deletions even while the full gallery is waiting to merge.
            step = .writeRecord
            try await writeChanges(account: account, remote: remote, photoDeletionsOnly: true)
            throw SessionPhotoError.limit
        }

        step = .writeRecord
        try await writeChanges(account: account, remote: remote)
        step = .verifyAccount
        guard try await verifyAccount() == account else { throw JournalCloudError.accountChanged }
    }

    private func readChanges(account: String, remote: inout [JournalRecordKey: JournalVersion],
                             step: inout JournalSyncStep) async throws -> [JournalChange] {
        var incoming: [JournalChange] = []
        var imageCounts: [UUID: Int] = [:]
        for (key, version) in remote where store.version(for: key).map({ $0 < version }) ?? true {
            if version.deleted {
                incoming.append(JournalChange(key: key, version: version, value: nil))
                continue
            }
            if case .photo(let sessionID, _) = key {
                let parent = JournalRecordKey.session(sessionID)
                if store.version(for: parent)?.deleted == true || remote[parent]?.deleted == true {
                    // Clear late attachments to a deleted session without downloading the image.
                    incoming.append(JournalChange(key: key, version: .next(after: version, deleted: true), value: nil))
                    continue
                }
                imageCounts[sessionID, default: 0] += 1
                guard imageCounts[sessionID, default: 0] <= SessionPhoto.limit else { throw SessionPhotoError.limit }
            }
            step = .readRecord
            let change = try await cloud.read(key, account: account)
            try Task.checkCancellation()
            guard change.key == key, change.version >= version else { throw JournalCloudError.conflict }
            incoming.append(change)
            remote[key] = change.version
        }
        return incoming
    }

    private func writeChanges(account: String, remote: [JournalRecordKey: JournalVersion],
                              photoDeletionsOnly: Bool = false) async throws {
        for key in store.syncKeys {
            guard let version = store.version(for: key),
                  !photoDeletionsOnly || (key.isPhoto && version.deleted),
                  remote[key].map({ $0 < version }) ?? true,
                  let change = try store.change(for: key) else { continue }
            try Task.checkCancellation()
            try await cloud.write(change, replacing: remote[key], account: account)
        }
    }

    private func report(_ error: Error, step: JournalSyncStep) {
        accountCheck = .failure(error as? JournalCloudError ?? .unavailable)
        if case SessionPhotoError.limit = error {
            lastDiagnostic = nil
            status = .photoLimit
            return
        }
        let cloudError = error as? JournalCloudError
        switch cloudError {
        case .diagnostic(let code): lastDiagnostic = code
        case .invalidRecord: lastDiagnostic = .invalidRecord
        case .conflict: lastDiagnostic = .conflict
        case .unavailable: lastDiagnostic = .unavailable
        case .signedOut, .accountChanged, .offline: lastDiagnostic = nil
        case nil: lastDiagnostic = .unexpected
        }
        if !reportedFailure, let code = lastDiagnostic {
            // A retry is part of the same episode until sync recovers or is reset.
            reportedFailure = store.analytics.consent?.captureSyncFailure(code, step: step) ?? false
        }
        switch cloudError {
        case .signedOut: status = .signedOut
        case .accountChanged where store.syncAccount != nil: status = .accountChanged
        case .offline: status = store.syncEnabled ? .offline : .off
        default: status = store.syncEnabled ? .unavailable : .off
        }
    }
}
