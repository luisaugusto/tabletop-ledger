import CloudKit
import Network
import Observation
import UIKit

enum SessionInvitation: Identifiable {
    case cloud(CKShare.Metadata)
    #if DEBUG && targetEnvironment(simulator)
    case fixture(ReceivedSession)
    #endif

    var id: CKRecord.ID {
        switch self {
        case .cloud(let metadata): metadata.share.recordID
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let session): CKRecord.ID(recordName: session.id, zoneID: session.zone)
        #endif
        }
    }
}

@MainActor @Observable final class SessionInvitationInbox {
    var invitation: SessionInvitation?

    func receive(_ metadata: CKShare.Metadata) {
        let next = SessionInvitation.cloud(metadata)
        if invitation?.id != next.id { invitation = next }
    }
}

@MainActor final class SessionSharingAppDelegate: NSObject, UIApplicationDelegate {
    static let inbox = SessionInvitationInbox()

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let metadata = options.cloudKitShareMetadata { Self.inbox.receive(metadata) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SessionSharingSceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Self.inbox.receive(metadata)
    }
}

@MainActor final class SessionSharingSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let metadata = options.cloudKitShareMetadata { SessionSharingAppDelegate.inbox.receive(metadata) }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        SessionSharingAppDelegate.inbox.receive(metadata)
    }
}

@MainActor @Observable final class SessionSharing: NSObject, UICloudSharingControllerDelegate {
    private(set) var received: [ReceivedSession] = []
    private(set) var owned: [UUID: SharedSessionRecap] = [:]
    var ownerError: String?

    private let journal: JournalStore
    private let cloud: CloudKitSessionSharing?
    private var removals: SharedSessionRemovals?
    @ObservationIgnored private var accountID: CKRecord.ID?
    @ObservationIgnored private var accountGeneration = 0
    @ObservationIgnored private var receivedGeneration = 0
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(journal: JournalStore, containerID: String?, removalsURL: URL? = nil) {
        self.journal = journal
        cloud = containerID.map(CloudKitSessionSharing.init(containerID:))
        removals = removalsURL.map(SharedSessionRemovals.init(url:))
    }

    var receivedIDs: Set<String> { Set(received.map(\.id)) }
    var visibleRecaps: [(id: String, recap: SharedSessionRecap)] { received.map { ($0.id, $0.recap) } }
    var isAvailable: Bool { cloud != nil }

    func accountChanged() {
        accountGeneration += 1
        worker?.cancel()
        worker = nil
        setAccount(nil)
    }

    func refresh() async {
        guard let cloud else { return }
        if let worker { await worker.value; return }
        let generation = accountGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.reload(cloud, generation: generation)
            if generation == self.accountGeneration { self.worker = nil }
        }
        worker = task
        await task.value
    }

    private func reload(_ cloud: CloudKitSessionSharing, generation: Int) async {
        do {
            let account = try await verifiedAccount(cloud, generation: generation)
            let revision = receivedGeneration
            do {
                let latest = try await cloud.received(previous: received, account: account)
                if revision == receivedGeneration, matches(account, generation: generation) {
                    setReceived(latest)
                }
            } catch where CloudKitSessionSharing.accessLost(error) {
                if revision == receivedGeneration, matches(account, generation: generation) { setReceived([]) }
            }
            let latestOwned = try await cloud.reconcileOwned(in: journal, account: account)
            if matches(account, generation: generation), owned != latestOwned { owned = latestOwned }
        } catch {
            guard generation == accountGeneration else { return }
            if (error as? CKError)?.code == .notAuthenticated || (error as? JournalCloudError) == .accountChanged {
                setAccount(nil)
            }
        }
    }

    func accept(_ invitation: SessionInvitation) async throws -> String {
        let session: ReceivedSession
        switch invitation {
        case .cloud(let metadata):
            guard let cloud else { throw JournalCloudError.signedOut }
            let generation = accountGeneration
            let account = try await verifiedAccount(cloud, generation: generation)
            session = try await cloud.accept(metadata, account: account)
            try Task.checkCancellation()
            guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
        #if DEBUG && targetEnvironment(simulator)
        case .fixture(let fixture):
            precondition(cloud == nil)
            session = fixture
        #endif
        }
        try removals?.restoreToView(session.id)
        receivedGeneration += 1
        setReceived(received.filter { $0.id != session.id } + [session])
        return session.id
    }

    #if DEBUG && targetEnvironment(simulator)
    func simulateRefresh(_ sessions: [ReceivedSession]) {
        precondition(cloud == nil)
        setReceived(sessions)
    }
    #endif

    func removeFromView(_ id: String) throws {
        guard receivedIDs.contains(id), removals != nil else { throw JournalCloudError.unavailable }
        try removals?.removeFromView(id)
        setReceived(received.filter { $0.id != id })
    }

    private func setReceived(_ sessions: [ReceivedSession]) {
        let visible = sessions.filter { removals?.contains($0.id) != true }.sorted {
            if $0.recap.day != $1.recap.day { return $0.recap.day > $1.recap.day }
            return $0.id < $1.id
        }
        if received != visible { received = visible }
    }

    private func setAccount(_ account: CKRecord.ID?) {
        guard accountID != account else { return }
        accountID = account
        owned = [:]
        received = []
    }

    private func verifiedAccount(_ cloud: CloudKitSessionSharing, generation: Int) async throws -> CKRecord.ID {
        let account = try await cloud.account()
        try Task.checkCancellation()
        guard generation == accountGeneration else { throw JournalCloudError.accountChanged }
        setAccount(account)
        return account
    }

    private func matches(_ account: CKRecord.ID, generation: Int) -> Bool {
        generation == accountGeneration && accountID == account && !Task.isCancelled
    }

    func controls(for sessionID: UUID, draft: SessionShareDraft?) async throws -> UIViewController {
        guard let cloud else { throw JournalCloudError.signedOut }
        let generation = accountGeneration
        let account = try await verifiedAccount(cloud, generation: generation)
        let existing = try await cloud.existingShare(for: sessionID, account: account)
        guard matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
        if let existing, draft == nil || CloudKitSessionSharing.hasInvitees(existing) {
            let controller = UICloudSharingController(share: existing, container: cloud.container)
            controller.availablePermissions = [.allowPrivate, .allowReadOnly]
            controller.delegate = self
            return controller
        }

        guard let draft else {
            owned[sessionID] = nil
            throw JournalCloudError.unavailable
        }
        let provider = NSItemProvider()
        provider.suggestedName = CloudKitSessionSharing.title
        provider.registerCKShare(container: cloud.container, allowedSharingOptions: Self.invitationOptions) { [weak self] in
            guard let self, await self.matches(account, generation: generation) else { throw JournalCloudError.accountChanged }
            guard await self.isCurrent(draft) else { throw JournalCloudError.conflict }
            return try await cloud.prepare(draft, account: account)
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { [weak self] _, _, _, error in
            Task { @MainActor in
                if let error { self?.reportOwnerError(error) }
                await self?.refresh()
            }
        }
        return controller
    }

    private func isCurrent(_ draft: SessionShareDraft) -> Bool {
        guard let session = journal.data.sessions.first(where: { $0.id == draft.sessionID }) else { return false }
        let current = SessionShareDraft(session: session, journal: journal)
        return current.recap == draft.recap && current.source.date == draft.source.date
    }

    static var invitationOptions: CKAllowedSharingOptions {
        CKAllowedSharingOptions(allowedParticipantPermissionOptions: [.readOnly],
                                allowedParticipantAccessOptions: [.specifiedRecipientsOnly])
    }

    func reportOwnerError(_ error: Error) {
        if (error as? CKError)?.code == .notAuthenticated || (error as? JournalCloudError) == .signedOut {
            ownerError = "Sign in to iCloud in Settings and try again."
        } else {
            ownerError = "Check your connection and try again."
        }
    }

    func itemTitle(for controller: UICloudSharingController) -> String? { CloudKitSessionSharing.title }

    func cloudSharingController(_ controller: UICloudSharingController, failedToSaveShareWithError error: Error) {
        reportOwnerError(error)
    }

    func cloudSharingControllerDidSaveShare(_ controller: UICloudSharingController) {
        Task { await refresh() }
    }

    func cloudSharingControllerDidStopSharing(_ controller: UICloudSharingController) {
        Task { await refresh() }
    }
}

func sessionSharingConnectivity() -> AsyncStream<Bool> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "app.luis.GameJournal.session-sharing"))
    }
}
