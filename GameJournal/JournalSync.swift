import Foundation
import Observation

enum JournalRecordKey: Hashable {
    case profile, player(UUID), session(UUID)

    var name: String {
        switch self {
        case .profile: "profile"
        case .player(let id): "player-\(id.uuidString)"
        case .session(let id): "session-\(id.uuidString)"
        }
    }

    init?(name: String) {
        if name == "profile" { self = .profile; return }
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
    case session(GameSession)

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
        case .signedOut: "Sign in to iCloud in the iPhone Settings app and try again."
        case .accountChanged: "The Apple Account changed. Check iCloud in the iPhone Settings app and try again."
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
    case off, syncing, upToDate, offline, signedOut, accountChanged, unavailable

    var title: String {
        switch self {
        case .off: "Stored on this iPhone"
        case .syncing: "Syncing your journal"
        case .upToDate: "Up to date"
        case .offline: "Waiting for a connection"
        case .signedOut: "iCloud sign-in needed"
        case .accountChanged: "Apple Account changed"
        case .unavailable: "iCloud Sync unavailable"
        }
    }

    var detail: String {
        switch self {
        case .off: "Use your journal across devices signed in to the same Apple Account."
        case .syncing: "You can keep logging games while your journal syncs."
        case .upToDate: "Your journal is in sync across your devices."
        case .offline: "Keep logging on this iPhone. Sync resumes when you’re back online."
        case .signedOut: "Keep logging on this iPhone. To turn on sync, sign in to iCloud in the iPhone Settings app."
        case .accountChanged: "Sync is paused. Your journal stays on this iPhone. Return to the previous Apple Account to resume sync."
        case .unavailable: "Keep logging on this iPhone. Sync will try again while the app is open."
        }
    }

    var icon: String {
        switch self {
        case .off: "icloud"
        case .syncing: "arrow.clockwise"
        case .upToDate: "checkmark.icloud"
        case .offline: "wifi.slash"
        case .signedOut, .accountChanged, .unavailable: "exclamationmark.icloud"
        }
    }

    var isPaused: Bool { self == .signedOut || self == .accountChanged }
}

@MainActor @Observable final class JournalSync {
    private(set) var status: JournalSyncStatus
    private(set) var isConfirmingAccount = false
    private(set) var verifiedAccount: String?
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
        verifiedAccount = nil
        status = store.syncEnabled ? .syncing : .off
        await refresh()
    }

    func turnOn(expectedAccount: String?) async throws {
        guard canChange, !store.syncEnabled else { return }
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
            verifiedAccount = account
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
            verifiedAccount = account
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
        var incoming: [JournalChange] = []
        for (key, version) in remote where store.version(for: key).map({ $0 < version }) ?? true {
            if version.deleted {
                incoming.append(JournalChange(key: key, version: version, value: nil))
            } else {
                step = .readRecord
                let change = try await cloud.read(key, account: account)
                try Task.checkCancellation()
                guard change.key == key, change.version >= version else { throw JournalCloudError.conflict }
                incoming.append(change)
                remote[key] = change.version
            }
        }
        step = .verifyAccount
        guard try await verifyAccount() == account else { throw JournalCloudError.accountChanged }
        step = .applyChanges
        if !incoming.isEmpty { status = .syncing }
        try store.merge(incoming)

        step = .writeRecord
        for key in store.syncKeys {
            guard let version = store.version(for: key), remote[key].map({ $0 < version }) ?? true,
                  let change = try store.change(for: key) else { continue }
            try Task.checkCancellation()
            try await cloud.write(change, replacing: remote[key], account: account)
        }
        step = .verifyAccount
        guard try await verifyAccount() == account else { throw JournalCloudError.accountChanged }
    }

    private func report(_ error: Error, step: JournalSyncStep) {
        verifiedAccount = nil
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
