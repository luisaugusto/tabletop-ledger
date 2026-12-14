import Foundation
import Observation

@MainActor @Observable final class JournalStore {
    private(set) var data: JournalData
    private(set) var error: String?
    private(set) var localRevision = 0
    let analytics: ProductAnalytics
    private let url: URL

    init(url: URL = URL.documentsDirectory.appending(path: "game-journal-v1.json"),
         analytics: ProductAnalytics = .disabled) {
        self.url = url
        self.analytics = analytics
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                data = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
                if data.players.isEmpty { data.players = JournalData().players }
            } else { data = JournalData() }
        } catch {
            data = JournalData()
            self.error = "Your journal could not be opened. Your existing file has not been changed. \(error.localizedDescription)"
        }
    }

    var me: Player { data.players.first(where: \.isMe) ?? data.players[0] }
    var syncEnabled: Bool { data.sync?.enabled == true }
    var syncAccount: String? { data.sync?.account }
    var syncKeys: [JournalRecordKey] {
        data.sync?.versions.keys.compactMap(JournalRecordKey.init(name:)) ?? []
    }

    func name(_ id: UUID) -> String { data.players.first { $0.id == id }?.name ?? "Unknown player" }

    func save(_ session: GameSession, players: [Player], creationSource: SessionCreationSource = .manual) throws {
        var next = data
        let key = JournalRecordKey.session(session.id)
        guard version(for: key)?.deleted != true else { throw CocoaError(.fileNoSuchFile) }
        for player in players where !next.players.contains(where: { $0.id == player.id }) {
            let playerKey = JournalRecordKey.player(player.id)
            guard !player.isMe, version(for: playerKey)?.deleted != true else { continue }
            next.players.append(player)
            mark(playerKey, in: &next)
        }
        let existingSession = next.sessions.first(where: { $0.id == session.id })
        if existingSession != session {
            put(session, in: &next.sessions)
            mark(key, in: &next)
        }
        try persist(next, operation: .saveSession)
        localRevision += 1
        if existingSession == nil {
            analytics.capture(.sessionCreated(source: creationSource, scoreMode: session.scoreFormat))
        }
    }

    func renameMe(_ name: String) throws {
        var next = data
        if let index = next.players.firstIndex(where: \.isMe), next.players[index].name != name {
            next.players[index].name = name
            mark(.profile, in: &next)
        }
        try persist(next, operation: .renameProfile)
        localRevision += 1
    }

    func deleteSession(_ id: UUID) throws {
        guard data.sessions.contains(where: { $0.id == id }) else { return }
        var next = data
        next.sessions.removeAll { $0.id == id }
        mark(.session(id), deleted: true, in: &next)
        try persist(next)
        localRevision += 1
    }

    func deletePlayer(_ id: UUID) throws {
        guard data.players.contains(where: { $0.id == id && !$0.isMe }) else { return }
        var next = data
        next.players.removeAll { $0.id == id }
        mark(.player(id), deleted: true, in: &next)
        try persist(next)
        localRevision += 1
    }

    func enableSync(account: String) throws {
        guard syncAccount == nil || syncAccount == account else { throw JournalCloudError.accountChanged }
        var next = data
        var sync = next.sync ?? JournalSyncMetadata()
        sync.account = account
        sync.enabled = true
        if !next.players.contains(where: \.isMe) { next.players.insert(Player(name: "Me", isMe: true), at: 0) }
        for player in next.players {
            // The placeholder on a fresh device must not overwrite a saved profile name.
            if player.isMe && player.name == "Me" { continue }
            let key = player.isMe ? JournalRecordKey.profile : .player(player.id)
            if sync.versions[key.name] == nil { sync.versions[key.name] = .next(after: nil) }
        }
        for session in next.sessions {
            let name = JournalRecordKey.session(session.id).name
            if sync.versions[name] == nil { sync.versions[name] = .next(after: nil) }
        }
        next.sync = sync
        try persist(next)
    }

    func disableSync() throws {
        var next = data
        next.sync?.enabled = false
        try persist(next)
    }

    func version(for key: JournalRecordKey) -> JournalVersion? { data.sync?.versions[key.name] }

    func change(for key: JournalRecordKey) throws -> JournalChange? {
        guard let version = version(for: key) else { return nil }
        if version.deleted { return JournalChange(key: key, version: version, value: nil) }
        let value: JournalRecordValue
        switch key {
        case .profile:
            value = .player(Player(id: JournalRecordValue.profileID, name: me.name, isMe: true))
        case .player(let id):
            guard let player = data.players.first(where: { $0.id == id }) else { throw JournalCloudError.invalidRecord }
            value = .player(player)
        case .session(let id):
            guard var session = data.sessions.first(where: { $0.id == id }) else { throw JournalCloudError.invalidRecord }
            remapEntries(in: &session, from: me.id, to: JournalRecordValue.profileID)
            value = .session(session)
        }
        return JournalChange(key: key, version: version, value: value)
    }

    func merge(_ changes: [JournalChange]) throws {
        guard syncEnabled else { return }
        var next = data
        var updated = false
        for change in changes {
            let key = change.key
            if let version = next.sync?.versions[key.name], version >= change.version { continue }
            guard change.version.deleted == (change.value == nil) else { throw JournalCloudError.invalidRecord }
            switch (key, change.value) {
            case (.profile, .player(let player)) where player.isMe && player.id == JournalRecordValue.profileID:
                var localProfile = me
                localProfile.name = player.name
                put(localProfile, in: &next.players)
            case (.player(let id), .player(let player)) where !player.isMe && player.id == id:
                guard id != me.id && id != JournalRecordValue.profileID else { throw JournalCloudError.invalidRecord }
                put(player, in: &next.players)
            case (.session(let id), .session(var session)) where session.id == id:
                remapEntries(in: &session, from: JournalRecordValue.profileID, to: me.id)
                put(session, in: &next.sessions)
            case (.player(let id), nil):
                guard id != me.id else { throw JournalCloudError.invalidRecord }
                next.players.removeAll { $0.id == id }
            case (.session(let id), nil):
                next.sessions.removeAll { $0.id == id }
            default:
                throw JournalCloudError.invalidRecord
            }
            next.sync?.versions[key.name] = change.version
            updated = true
        }
        if updated { try persist(next) }
    }

    private func mark(_ key: JournalRecordKey, deleted: Bool = false, in journal: inout JournalData) {
        var sync = journal.sync ?? JournalSyncMetadata()
        sync.versions[key.name] = .next(after: sync.versions[key.name], deleted: deleted)
        journal.sync = sync
    }

    private func remapEntries(in session: inout GameSession, from: UUID, to: UUID) {
        for index in session.entries.indices where session.entries[index].playerID == from {
            session.entries[index].playerID = to
        }
    }

    private func put<Item: Identifiable>(_ item: Item, in items: inout [Item]) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
        else { items.append(item) }
    }

    private func persist(_ next: JournalData, operation: JournalWriteOperation? = nil) throws {
        guard error == nil else { throw CocoaError(.fileReadCorruptFile) }
        do {
            let encoded = try JSONEncoder().encode(next)
            try encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            if let operation { analytics.captureWriteFailure(operation) }
            throw error
        }
        data = next
    }
}
