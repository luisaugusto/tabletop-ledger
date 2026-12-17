import Foundation
#if canImport(GameJournal)
@testable import GameJournal
#endif

@MainActor final class SyntheticJournalCloud: JournalCloud {
    var account: String? = "synthetic-account-a"
    var accountError: JournalCloudError?
    var records: [String: [JournalRecordKey: JournalChange]] = [:]
    var dataRequests: [String] = []
    var successfulWrites = 0
    var loseNextWriteResponse = false
    var afterRead: (() async -> Void)?
    var beforeWrite: (() throws -> Void)?

    func currentAccount() async throws -> String? {
        if let accountError { throw accountError }
        return account
    }

    func versions(account: String) async throws -> [JournalRecordKey: JournalVersion] {
        try authorize(account)
        return records[account, default: [:]].mapValues(\.version)
    }

    func read(_ key: JournalRecordKey, account: String) async throws -> JournalChange {
        try authorize(account)
        guard let change = records[account]?[key] else { throw JournalCloudError.conflict }
        let action = afterRead
        afterRead = nil
        await action?()
        return change
    }

    func write(_ change: JournalChange, replacing: JournalVersion?, account: String) async throws {
        try authorize(account)
        let action = beforeWrite
        beforeWrite = nil
        try action?()
        guard records[account]?[change.key]?.version == replacing else { throw JournalCloudError.conflict }
        records[account, default: [:]][change.key] = change
        successfulWrites += 1
        if loseNextWriteResponse {
            loseNextWriteResponse = false
            throw JournalCloudError.offline
        }
    }

    private func authorize(_ expected: String) throws {
        try Task.checkCancellation()
        if let accountError { throw accountError }
        guard let account else { throw JournalCloudError.signedOut }
        guard expected == account else { throw JournalCloudError.accountChanged }
        dataRequests.append(account)
    }
}

@MainActor enum SyncStorageScenarios {
    private static let accountA = "synthetic-account-a"
    private static let accountB = "synthetic-account-b"

    private struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(errorDescription: message) }
    }

    private static func legacySessionObject(_ session: GameSession) throws -> [String: Any] {
        let encoded = try JSONEncoder().encode(session)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw Failure(errorDescription: "A legacy session requires a JSON object")
        }
        object.removeValue(forKey: "photos")
        object.removeValue(forKey: "coverPhotoID")
        object["photo"] = session.photos.first?.data.base64EncodedString()
        return object
    }

    static func legacySessionValue(_ session: GameSession) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["session": ["_0": legacySessionObject(session)]])
    }

    static func migrationAndRetry(in root: URL) async throws {
        let url = root.appendingPathComponent("legacy.json")
        let me = Player(name: "Synthetic Morgan", isMe: true)
        let friend = Player(name: "Synthetic Robin")
        var session = GameSession(game: "Synthetic grove", date: Date(timeIntervalSince1970: 1_700_000_000),
                                  entries: [Entry(playerID: me.id, score: "31", isWinner: true), Entry(playerID: friend.id)],
                                  rating: 4, notes: "Synthetic legacy notes")
        session.photos = [.legacy(Data([0x11, 0x22, 0x33]), sessionID: session.id)]
        let players = try JSONSerialization.jsonObject(with: JSONEncoder().encode([me, friend]))
        let legacyBytes = try JSONSerialization.data(withJSONObject: ["players": players,
                                                                       "sessions": [legacySessionObject(session)]])
        try legacyBytes.write(to: url)

        let cloud = SyntheticJournalCloud()
        let first = JournalStore(url: url)
        let sync = JournalSync(store: first, cloud: cloud)
        await sync.refresh()
        await sync.refresh(checkAccount: true)
        try check(sync.status == .off && !first.syncEnabled && cloud.dataRequests.isEmpty, "Opt-out permits no cloud data operations")
        let unchanged = try Data(contentsOf: url)
        try check(legacyBytes == unchanged, "Opening the sync settings preserves the v1 file")

        try await sync.turnOn(expectedAccount: sync.verifiedAccount)
        try check(first.syncEnabled && sync.status == .syncing && cloud.dataRequests.isEmpty, "Only verified consent persists the opt-in")
        cloud.loseNextWriteResponse = true
        await sync.refresh()
        try check(sync.status == .offline && sync.showsTurnOff, "Lost acknowledgement leaves a retryable opt-in")
        try check(cloud.successfulWrites == 1, "The server accepted one write before losing its response")

        let reopened = JournalStore(url: url)
        let retry = JournalSync(store: reopened, cloud: cloud)
        await retry.refresh()
        await retry.refresh()
        try check(retry.status == .upToDate && cloud.successfulWrites == 4, "Retry completes the distinct records without reuploading acknowledged versions")
        try check(reopened.data.sessions == [session] && reopened.data.players == [me, friend], "Migration preserves the v1 journal, photo, IDs and entries")

        let other = JournalStore(url: root.appendingPathComponent("second.json"))
        let localMe = other.me.id
        let secondSync = JournalSync(store: other, cloud: cloud)
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()
        var expectedSession = session
        expectedSession.entries[0].playerID = localMe
        try check(secondSync.status == .upToDate && other.data.sessions == [expectedSession], "Second device gets all session fields including photo bytes")
        try check(other.me.id == localMe && other.me.name == me.name && other.data.players.count == 2, "A fresh profile adopts the cloud name without duplicating Me")
        try check(other.name(friend.id) == friend.name, "App-owned players keep their IDs")
        await secondSync.refresh()
        try check(cloud.successfulWrites == 4, "Reading a journal on a second device does not create duplicate records")

        // Round-trip an edit without a competing change. Each device must keep its own Me ID.
        var edited = other.data.sessions[0]
        edited.notes = "Rematch on the river map"
        edited.entries[0].score = "97"
        try other.save(edited, players: [])
        await secondSync.refresh()
        await retry.refresh()
        edited.entries[0].playerID = me.id
        let returned = JournalStore(url: url)
        try check(returned.data.sessions == [edited] && returned.me.id == me.id,
                  "The original device reopens one updated session with its local Me, original players and photo")
    }

    static func conflictsAndDeletions(in root: URL) async throws {
        let cloud = SyntheticJournalCloud()
        let first = JournalStore(url: root.appendingPathComponent("first.json"))
        let secondURL = root.appendingPathComponent("second.json")
        let second = JournalStore(url: secondURL)
        let firstSync = JournalSync(store: first, cloud: cloud)
        let secondSync = JournalSync(store: second, cloud: cloud)
        let friend = Player(name: "Synthetic Fern")
        var session = GameSession(game: "Synthetic game", entries: [Entry(playerID: first.me.id), Entry(playerID: friend.id, score: "12")])
        try session.appendPhoto(Data([0x12]))
        let key = JournalRecordKey.session(session.id)
        try first.save(session, players: [friend])
        try await firstSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()

        try check(second.data.sessions.count == 1, "A peer can edit a downloaded session")
        var peerEdit = second.data.sessions[0]
        peerEdit.notes = "Synthetic edit on second device"
        try second.save(peerEdit, players: [])
        session.notes = "Synthetic edit on first device"
        try first.save(session, players: [])
        guard let a = try first.change(for: key), let b = try second.change(for: key) else {
            throw Failure(errorDescription: "Both edits have persistent versions")
        }
        let winner = max(a.version, b.version)
        cloud.beforeWrite = { cloud.records[accountA, default: [:]][key] = b }
        await firstSync.refresh()
        await secondSync.refresh()
        await firstSync.refresh()
        try check(first.version(for: key) == winner && second.version(for: key) == winner, "Edits converge after a conditional write conflict")
        try check(first.data.sessions[0].notes == second.data.sessions[0].notes, "A whole-record winner is deterministic")

        session = first.data.sessions[0]
        session.photos = []
        try first.save(session, players: [])
        await firstSync.refresh()
        await secondSync.refresh()
        try check(second.data.sessions[0].photos.isEmpty, "An explicit photo removal propagates")

        try first.deletePlayer(friend.id)
        await firstSync.refresh()
        await secondSync.refresh()
        try check(second.name(friend.id) == "Unknown player" && second.data.sessions[0].entries[1].score == "12",
                  "Deleting a player preserves historical scores")
        let stale = second.data.sessions[0]
        try second.save(stale, players: [friend])
        try check(second.name(friend.id) == "Unknown player", "A stale session editor cannot resurrect a deleted player")

        try secondSync.turnOff()
        try second.deleteSession(session.id)
        for attempt in 1...3 {
            session.notes = "Synthetic stale edit \(attempt)"
            try first.save(session, players: [])
        }
        await firstSync.refresh()
        let reopened = JournalStore(url: secondURL)
        let reconnect = JournalSync(store: reopened, cloud: cloud)
        try await reconnect.turnOn(expectedAccount: nil)
        await reconnect.refresh()
        await firstSync.refresh()
        try check(first.data.sessions.isEmpty && reopened.data.sessions.isEmpty, "A persisted deletion beats even a newer edit of the same session")
        try check(cloud.records[accountA]?[key]?.value == nil && cloud.records[accountA]?[key]?.version.deleted == true,
                  "The cloud tombstone contains no journal payload")
        do {
            try first.save(session, players: [])
            throw Failure(errorDescription: "A deleted session was resurrected")
        } catch is CocoaError {}
        try first.deleteSession(session.id)
        try first.deletePlayer(first.me.id)
        try check(first.me.isMe, "Repeating a deletion and attempting to delete Me are harmless")
    }

    static func gallerySync(in root: URL) async throws {
        let cloud = SyntheticJournalCloud()
        let firstURL = root.appendingPathComponent("gallery-first.json")
        let first = JournalStore(url: firstURL)
        let second = JournalStore(url: root.appendingPathComponent("gallery-second.json"))
        let firstSync = JournalSync(store: first, cloud: cloud)
        let secondSync = JournalSync(store: second, cloud: cloud)
        var legacy = GameSession(game: "Synthetic photo archive")
        let legacyPhoto = SessionPhoto.legacy(Data([0x10]), sessionID: legacy.id)
        legacy.photos = [legacyPhoto]
        let sessionKey = JournalRecordKey.session(legacy.id)
        let legacyKey = JournalRecordKey.photo(sessionID: legacy.id, photoID: legacyPhoto.id)
        let legacyValue = try JSONDecoder().decode(JournalRecordValue.self, from: legacySessionValue(legacy))
        cloud.records[accountA] = [sessionKey: JournalChange(key: sessionKey, version: .next(after: nil), value: legacyValue)]
        try await firstSync.turnOn(expectedAccount: nil)
        try await secondSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        await secondSync.refresh()
        try check(first.data.sessions == [legacy] && second.data.sessions == [legacy], "Older cloud payload migrates without changing bytes or identity")
        try check(legacy.coverPhotoID == nil && first.data.sessions[0].coverPhoto == legacyPhoto,
                  "A single pre-gallery attachment is the default cover")
        try check(cloud.records[accountA]?[legacyKey]?.value == .photo(legacyPhoto), "The legacy photo uses its own stable record")

        cloud.accountError = .offline
        var firstDraft = first.data.sessions[0]
        var secondDraft = second.data.sessions[0]
        try firstDraft.appendPhoto(Data([0x20]))
        try firstDraft.appendPhoto(Data([0x30]))
        try secondDraft.appendPhoto(Data([0x40]))
        try first.save(firstDraft, players: [])
        try second.save(secondDraft, players: [])
        await firstSync.refresh()
        try check(firstSync.status == .offline && JournalStore(url: firstURL).data.sessions == [firstDraft],
                  "Offline additions survive a reopen in their selection order")
        let writesBeforeReconnect = cloud.successfulWrites
        cloud.accountError = nil
        cloud.loseNextWriteResponse = true
        await firstSync.refresh()
        try check(firstSync.status == .offline, "An interrupted attachment upload is retryable")
        await firstSync.refresh()
        await secondSync.refresh()
        await firstSync.refresh()
        let expected = (firstDraft.photos + secondDraft.photos.dropFirst()).sorted(by: SessionPhoto.precedes)
        try check(first.data.sessions[0].photos == expected && second.data.sessions[0].photos == expected,
                  "Independent offline additions keep stable order and all unique attachments")
        try check(cloud.successfulWrites == writesBeforeReconnect + 3 && cloud.records[accountA]?.count == 5,
                  "Retries reuse attachment identities and leave the session metadata untouched")

        var olderEdit = legacy.withoutPhotos
        olderEdit.notes = "Synthetic notes from an older client"
        let oldWrite = try JSONDecoder().decode(JournalRecordValue.self, from: legacySessionValue(olderEdit))
        let oldVersion = JournalVersion.next(after: cloud.records[accountA]?[sessionKey]?.version)
        cloud.records[accountA]?[sessionKey] = JournalChange(key: sessionKey, version: oldVersion, value: oldWrite)
        await firstSync.refresh()
        await secondSync.refresh()
        try check(first.data.sessions[0].notes == olderEdit.notes && first.data.sessions[0].photos == expected,
                  "Legacy writes without a photo update metadata and preserve the gallery")

        var staleEditor = first.data.sessions[0]
        let baseline = SessionPhotoBaseline(staleEditor)
        var otherEdit = second.data.sessions[0]
        otherEdit.photos.removeFirst()
        try otherEdit.appendPhoto(Data([0x50]))
        try second.save(otherEdit, players: [])
        await secondSync.refresh()
        await firstSync.refresh()
        staleEditor.notes = "Synthetic notes from the open editor"
        try first.save(staleEditor, players: [], photoBaseline: baseline)
        await firstSync.refresh()
        await secondSync.refresh()
        try check(second.data.sessions[0].notes == staleEditor.notes && second.data.sessions[0].photos == otherEdit.photos,
                  "Saving notes from a stale editor preserves both the synced addition and the removal")
        try check(cloud.records[accountA]?[legacyKey]?.version.deleted == true,
                  "A removed migrated photo retains its tombstone without image bytes")

        let replayedLegacy = JournalChange(key: sessionKey, version: .next(after: cloud.records[accountA]?[sessionKey]?.version),
                                           value: legacyValue)
        cloud.records[accountA]?[sessionKey] = replayedLegacy
        let restore = JournalStore(url: root.appendingPathComponent("gallery-restore.json"))
        let restoreSync = JournalSync(store: restore, cloud: cloud)
        try await restoreSync.turnOn(expectedAccount: nil)
        await restoreSync.refresh()
        try check(restore.data.sessions[0].photos == otherEdit.photos, "A fresh device cannot revive a legacy photo with a tombstone")

        try restore.deleteSession(legacy.id)
        await restoreSync.refresh()
        await firstSync.refresh()
        try check(first.data.sessions.isEmpty && cloud.records[accountA]?.values.allSatisfy { $0.value == nil } == true,
                  "Deleting a session clears its metadata and all private image payloads")
    }

    static func coverPhotoSync(in root: URL) async throws {
        let cloud = SyntheticJournalCloud()
        let firstURL = root.appendingPathComponent("cover-first.json")
        let secondURL = root.appendingPathComponent("cover-second.json")
        let first = JournalStore(url: firstURL)
        let second = JournalStore(url: secondURL)
        let firstSync = JournalSync(store: first, cloud: cloud)
        let secondSync = JournalSync(store: second, cloud: cloud)
        var session = GameSession(game: "Synthetic covers")
        try session.appendPhoto(Data([1]))
        try session.appendPhoto(Data([2]))
        try first.save(session, players: [])
        try await firstSync.turnOn(expectedAccount: nil)
        try await secondSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        await secondSync.refresh()
        var stale = second.data.sessions[0]
        let baseline = SessionPhotoBaseline(stale)
        let attachments = cloud.records[accountA]?.filter { $0.key.isPhoto }
        let writes = cloud.successfulWrites

        session.coverPhotoID = session.photos[1].id
        try first.save(session, players: [], photoBaseline: baseline)
        let reopened = JournalStore(url: firstURL)
        try check(reopened.data.sessions == [session] && reopened.data.sessions[0].coverPhoto == session.photos[1],
                  "A cover-only edit reopens with the same ordered attachments and chosen ID")
        await firstSync.refresh()
        await secondSync.refresh()
        try check(second.data.sessions == [session] && cloud.successfulWrites == writes + 1 &&
                  cloud.records[accountA]?.filter { $0.key.isPhoto } == attachments,
                  "Changing the cover syncs only the parent metadata")
        stale.notes = "Synthetic concurrent edit"
        try second.save(stale, players: [], photoBaseline: baseline)
        try check(second.data.sessions[0].coverPhotoID == session.coverPhotoID,
                  "An unrelated edit from an open editor preserves the synced cover")

        var updated = second.data.sessions[0]
        try updated.appendPhoto(Data([3]))
        updated.coverPhotoID = updated.photos[2].id
        try second.save(updated, players: [])
        cloud.loseNextWriteResponse = true
        await secondSync.refresh()
        await firstSync.refresh()
        let partial = JournalStore(url: firstURL)
        try check(secondSync.status == .offline && partial.data.sessions[0].coverPhotoID == updated.coverPhotoID &&
                  partial.data.sessions[0].coverPhoto == session.photos.first,
                  "A parent arriving before its image keeps the pending ID but shows the first available photo")
        let retry = JournalSync(store: partial, cloud: cloud)
        await secondSync.refresh()
        await retry.refresh()
        try check(partial.data.sessions == [updated] && partial.data.sessions[0].coverPhoto == updated.photos[2],
                  "The delayed asset becomes the cover after reopening and syncing")

        updated.photos.removeFirst()
        try second.save(updated, players: [])
        await secondSync.refresh()
        await retry.refresh()
        try check(partial.data.sessions[0].coverPhoto == updated.photos[1], "Removing another photo preserves the cover by ID")
        let beforeRemoval = SessionPhotoBaseline(updated)
        updated.photos.removeLast()
        try second.save(updated, players: [], photoBaseline: beforeRemoval)
        await secondSync.refresh()
        await retry.refresh()
        var afterRemoval = partial.data.sessions[0]
        try check(afterRemoval.coverPhotoID == nil && afterRemoval.coverPhoto == session.photos[1],
                  "Removing the selected photo falls back to the first remaining photo on the other device")
        afterRemoval.photos.removeAll()
        try partial.save(afterRemoval, players: [])
        await retry.refresh()
        await secondSync.refresh()
        let empty = JournalStore(url: secondURL)
        try check(empty.data.sessions[0].photos.isEmpty && empty.data.sessions[0].coverPhoto == nil,
                  "Removing the last attachment leaves no cover after sync and reopen")
    }

    static func galleryCapacityConflict(in root: URL) async throws {
        let cloud = SyntheticJournalCloud()
        let first = JournalStore(url: root.appendingPathComponent("capacity-first.json"))
        let second = JournalStore(url: root.appendingPathComponent("capacity-second.json"))
        let firstSync = JournalSync(store: first, cloud: cloud)
        let secondSync = JournalSync(store: second, cloud: cloud)
        var firstDraft = GameSession(game: "Synthetic full gallery")
        for index in 0..<(SessionPhoto.limit - 2) { try firstDraft.appendPhoto(Data([UInt8(index)])) }
        try first.save(firstDraft, players: [])
        try await firstSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()
        var secondDraft = second.data.sessions[0]
        for value: UInt8 in [30, 31] { try firstDraft.appendPhoto(Data([value])) }
        for value: UInt8 in [40, 41] { try secondDraft.appendPhoto(Data([value])) }
        try first.save(firstDraft, players: [])
        try second.save(secondDraft, players: [])
        await firstSync.refresh()
        await secondSync.refresh()
        try check(secondSync.status == .photoLimit && second.data.sessions[0].photos == secondDraft.photos,
                  "An over-capacity merge retains every local attachment")

        let removed = secondDraft.photos.removeFirst()
        let key = JournalRecordKey.photo(sessionID: secondDraft.id, photoID: removed.id)
        try second.save(secondDraft, players: [])
        await secondSync.refresh()
        try check(secondSync.status == .photoLimit && cloud.records[accountA]?[key]?.version.deleted == true,
                  "Removing a photo can sync even while the gallery is still over capacity")
        secondDraft.photos.removeFirst()
        try second.save(secondDraft, players: [])
        await secondSync.refresh()
        await firstSync.refresh()
        let expected = (secondDraft.photos + firstDraft.photos.suffix(2)).sorted(by: SessionPhoto.precedes)
        try check(secondSync.status == .upToDate && first.data.sessions[0].photos == expected && second.data.sessions[0].photos == expected,
                  "After the explicit removals both devices converge at capacity")
    }

    static func accountIsolation(in root: URL) async throws {
        let url = root.appendingPathComponent("account.json")
        let store = JournalStore(url: url)
        let cloud = SyntheticJournalCloud()
        let sync = JournalSync(store: store, cloud: cloud)
        var session = GameSession(game: "Synthetic journal A", entries: [Entry(playerID: store.me.id)])
        try store.save(session, players: [])
        cloud.accountError = .offline
        await sync.refresh(checkAccount: true)
        try check(sync.status == .off && sync.accountCheck == .failure(.offline) && cloud.dataRequests.isEmpty,
                  "Setup explains offline verification without activating sync or reading cloud data")
        cloud.accountError = nil
        cloud.account = nil
        await sync.refresh(checkAccount: true)
        try check(!sync.canChange && sync.status == .signedOut && !store.syncEnabled, "Signed-out devices stay local")
        do {
            try await sync.turnOn(expectedAccount: accountA)
            throw Failure(errorDescription: "A confirmation after sign-out must report the reason")
        } catch JournalCloudError.signedOut {}
        try check(!store.syncEnabled && store.data.sessions == [session], "Sign-out during setup preserves the save")

        cloud.account = accountA
        await sync.accountChanged()
        try check(sync.verifiedAccount == accountA && cloud.dataRequests.isEmpty,
                  "A recovered account check can be confirmed without sending journal data")
        cloud.account = accountB
        do {
            try await sync.turnOn(expectedAccount: accountA)
            throw Failure(errorDescription: "Consent for a different Apple Account was accepted")
        } catch JournalCloudError.accountChanged {}
        try check(store.syncAccount == nil && cloud.dataRequests.isEmpty, "Rejected consent has no side effects")

        cloud.account = accountA
        try await sync.turnOn(expectedAccount: nil)
        await sync.refresh()
        let requests = cloud.dataRequests.count
        cloud.account = nil
        await sync.accountChanged()
        session.notes = "Synthetic offline edit"
        try store.save(session, players: [])
        await sync.refresh()
        try check(sync.status == .signedOut && !sync.showsTurnOff && store.syncAccount == accountA, "Sign-out retains opt-in and its account binding")

        cloud.account = accountB
        await sync.accountChanged()
        try check(sync.status == .accountChanged && !sync.canChange, "A different account cannot enable or resume the bound journal")
        try check(cloud.dataRequests.count == requests && cloud.records[accountB] == nil, "Sign-out and switching accounts never use journal data operations")

        cloud.account = accountA
        await sync.accountChanged()
        try check(sync.status == .upToDate && store.data.sessions == [session], "Reconnecting to the bound account sends queued edits")
        let priorRemote = cloud.records[accountA]
        try sync.turnOff()
        session.notes = "Synthetic local-only edit"
        try store.save(session, players: [])
        let localPlayerID = store.me.id
        let localName = "Synthetic local display name"
        try store.renameMe(localName)
        await sync.refresh()
        let reopened = JournalStore(url: url)
        let secondSync = JournalSync(store: reopened, cloud: cloud)
        await secondSync.refresh(checkAccount: true)
        try check(!reopened.syncEnabled && reopened.syncAccount == accountA && reopened.data.sessions == [session], "Turn-off preserves the device copy, opt-out and binding on disk")
        try check(reopened.me.name == localName && reopened.me.id == localPlayerID,
                  "Renaming while sync is off persists the display name and preserves the profile identity")
        try check(cloud.records[accountA] == priorRemote, "Turn-off leaves the other devices' copy available")

        try await secondSync.turnOn(expectedAccount: nil)
        let remote = GameSession(game: "Synthetic incoming record")
        let key = JournalRecordKey.session(remote.id)
        cloud.records[accountA, default: [:]][key] = JournalChange(key: key, version: .next(after: nil), value: .session(remote))
        cloud.afterRead = {
            cloud.account = accountB
            await secondSync.accountChanged()
        }
        await secondSync.refresh()
        try check(!reopened.data.sessions.contains(where: { $0.id == remote.id }), "An in-flight fetch canceled by a switch never merges")
        try check(secondSync.status == .accountChanged && !cloud.dataRequests.contains(accountB), "A replaced sync run stays paused for the new account")

        cloud.account = accountA
        await secondSync.accountChanged()
        try check(reopened.data.sessions.contains(where: { $0.id == remote.id }), "The original account can reconcile after the interruption")
        cloud.accountError = .unavailable
        await secondSync.refresh()
        try check(secondSync.status == .unavailable && secondSync.showsTurnOff, "Service errors keep local mode and opt-out available")
        try check(secondSync.previewDiagnostic == .unavailable, "Generic service errors expose only a safe diagnostic")
        cloud.accountError = .diagnostic(.creatorMissing)
        await secondSync.refresh()
        try check(secondSync.previewDiagnostic?.rawValue == "CK-CREATOR-MISSING", "Preview can identify missing creator without exposing identity")
        cloud.accountError = nil
        await secondSync.refresh()
        try check(secondSync.status == .upToDate && secondSync.previewDiagnostic == nil, "Recovery hides the last diagnostic")
        try check(JournalSync.showsPreviewDiagnostics(bundleID: "app.luis.GameJournal.preview"), "The Preview app can show diagnostics")
        try check(!JournalSync.showsPreviewDiagnostics(bundleID: "app.luis.GameJournal"), "The production app does not show diagnostics")
    }
}
