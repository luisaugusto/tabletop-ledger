import Foundation

/// Uses only synthetic records in a unique directory below the supplied test root.
@main
struct StoreTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(description: message) }
    }

    static func expectFailure(_ operation: () throws -> Void) throws {
        do { try operation() }
        catch { return }
        throw Failure(description: "Expected operation to throw")
    }

    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw Failure(description: "Supply a scratch directory inside this checkout")
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var events: [ProductEvent] = []
        var analyticsEnabled = true
        let analytics = ProductAnalytics { events.append($0) }.gated { analyticsEnabled }
        let manualCreation = ProductEvent.sessionCreated(source: .manual, scoreMode: .single)
        let url = root.appendingPathComponent("synthetic.json")
        let store = JournalStore(url: url, analytics: analytics)
        try check(store.error == nil && store.data.sessions.isEmpty, "New journal starts empty")
        try check(store.data.players.count == 1 && store.me.isMe, "New journal includes Me")
        try check(!FileManager.default.fileExists(atPath: url.path), "Opening does not create a journal")
        try check(events.isEmpty, "Opening a journal does not capture analytics")
        try check(store.name(UUID()) == "Unknown player", "Missing player lookup is safe")

        let me = store.me
        let friend = Player(name: "Synthetic Alex")
        let retainedCategory = ScoreCategory(name: "Synthetic retained category")
        var session = GameSession(
            game: "Synthetic game", date: Date(timeIntervalSince1970: 1_700_000_000),
            entries: [Entry(playerID: me.id, isWinner: true),
                      Entry(playerID: friend.id, score: "37", subtotals: [retainedCategory.id: "10"])],
            rating: 4, notes: "Synthetic notes", photos: [SessionPhoto(data: Data([0x01, 0x02, 0x03]))],
            scoreCategories: [retainedCategory]
        )
        try store.save(session, players: [me, friend, friend])
        try check(store.data.players == [me, friend], "Save deduplicates players by identity")
        try check(store.name(friend.id) == friend.name, "Saved player lookup")
        try check(store.data.sessions == [session], "Save appends a new session")
        try check(events == [manualCreation], "A manual save captures Single score even with retained breakdown data")
        let reopened = JournalStore(url: url)
        try check(reopened.error == nil, "Saved journal can be reopened")
        try check(reopened.data.players == store.data.players, "Players survive reopening")
        try check(reopened.data.sessions == [session], "All session fields and photo survive reopening")

        session.game = "Synthetic edited game"
        session.entries[0].score = "81"
        session.entries[1].isWinner = true
        session.photos = []
        session.scoreFormat = .breakdown
        try store.save(session, players: [friend])
        try check(JournalStore(url: url).data.sessions == [session],
                  "An edit fills in a blank score and persists other changed fields on the original record")
        try check(events == [manualCreation], "Editing the scoring format does not capture a creation")
        let second = session.playAgainDraft()
        try store.save(second, players: [], creationSource: .playAgain)
        try check(store.data.sessions == [session, second], "Edit replaces by identity and preserves order")
        try store.renameMe("Synthetic Me")
        try check(store.me.id == me.id && store.me.name == "Synthetic Me", "Rename preserves identity")
        try check(store.data.players[1] == friend, "Rename preserves other players")
        let renamed = JournalStore(url: url)
        try check(renamed.me.name == "Synthetic Me", "Rename persists to disk")
        try check(renamed.data.sessions == [session, second], "Rename preserves sessions on disk")

        let fallbackURL = root.appendingPathComponent("no-me.json")
        try JSONEncoder().encode(JournalData(players: [friend], sessions: [second]))
            .write(to: fallbackURL, options: .atomic)
        let fallback = JournalStore(url: fallbackURL)
        try check(fallback.me == friend, "Missing Me falls back to the first player")
        try fallback.renameMe("No matching player")
        try check(JournalStore(url: fallbackURL).data.players == [friend], "Rename without Me preserves players")

        for (index, invalid) in [Data("invalid JSON".utf8), Data("{\"players\":false}".utf8)].enumerated() {
            let corruptURL = root.appendingPathComponent("corrupt-\(index).json")
            try invalid.write(to: corruptURL)
            let corrupt = JournalStore(url: corruptURL, analytics: analytics)
            try check(corrupt.error != nil, "Invalid journal surfaces an error")
            try check(corrupt.data.sessions.isEmpty && corrupt.me.isMe, "Invalid journal has safe fallback data")
            let originalPlayers = corrupt.data.players
            try expectFailure { try corrupt.save(session, players: [friend]) }
            try expectFailure { try corrupt.renameMe("Must not persist") }
            try check(corrupt.data.players == originalPlayers && corrupt.data.sessions.isEmpty,
                      "Blocked writes preserve in-memory data")
            let remainingBytes = try Data(contentsOf: corruptURL)
            try check(remainingBytes == invalid, "Blocked writes preserve original bytes")
        }

        let missingParentURL = root.appendingPathComponent("missing/failed-write.json")
        let unwritable = JournalStore(url: missingParentURL, analytics: analytics)
        let originalPlayers = unwritable.data.players
        try expectFailure { try unwritable.save(session, players: [friend]) }
        try expectFailure { try unwritable.renameMe("Must not persist") }
        try check(unwritable.data.players == originalPlayers && unwritable.data.sessions.isEmpty,
                  "Disk write failures do not commit in-memory changes")
        try check(!FileManager.default.fileExists(atPath: missingParentURL.path), "Failed write creates no journal")
        let expectedCreations: [ProductEvent] = [manualCreation, .sessionCreated(source: .playAgain, scoreMode: .single)]
        try check(events == expectedCreations,
                  "Only successful creations capture events, with their original source and Single score")

        let scoringURL = root.appendingPathComponent("scoring-analytics.json")
        let category = ScoreCategory(name: "Buildings")
        let scoring = JournalStore(url: scoringURL, analytics: analytics)
        let scored = GameSession(
            game: "Synthetic score formats",
            entries: [Entry(playerID: me.id, score: "19", isWinner: true, subtotals: [category.id: "-4"]),
                      Entry(playerID: friend.id, score: "34", subtotals: [category.id: "0"])],
            scoreFormat: .breakdown,
            scoreCategories: [category]
        )
        try scoring.save(scored, players: [me, friend])
        let breakdown = JournalStore(url: scoringURL)
        try check(breakdown.data.sessions == [scored], "Breakdown format and both sets of scores survive reopening")
        let expectedWithBreakdown = expectedCreations + [.sessionCreated(source: .manual, scoreMode: .breakdown)]
        try check(events == expectedWithBreakdown, "A new manual save captures Score breakdown when selected")

        try await testAnalyticsConsent(in: root)
        try await testGameCatalog(in: root)
        try testScoringPersistence(at: root.appendingPathComponent("scoring.json"))

        analyticsEnabled = false
        let optedOutSessions = [GameSession(game: "Synthetic private single", scoreFormat: .single),
                               GameSession(game: "Synthetic private breakdown", scoreFormat: .breakdown)]
        for newSession in optedOutSessions {
            try store.save(newSession, players: [])
        }
        try check(JournalStore(url: url).data.sessions == [session, second] + optedOutSessions,
                  "Both scoring formats persist when analytics is off")
        try check(events == expectedWithBreakdown, "Opted-out saves emit no analytics in either scoring format")

        let replayURL = root.appendingPathComponent("replay.json")
        let replayStore = JournalStore(url: replayURL)
        var source = session
        source.entries = [Entry(playerID: friend.id, score: "42", isWinner: true)]
        let earlier = GameSession(game: "Synthetic earlier game", entries: [Entry(playerID: friend.id)])
        try replayStore.save(source, players: [friend])
        try replayStore.save(earlier, players: [])
        let originalSessions = replayStore.data.sessions
        let originalBytes = try Data(contentsOf: replayURL)
        let discarded = source.playAgainDraft()
        try check(replayStore.data.sessions == originalSessions, "Draft creation does not mutate the store")
        let unchangedBytes = try Data(contentsOf: replayURL)
        try check(unchangedBytes == originalBytes, "Discarding a draft does not save")
        var saved = source.playAgainDraft()
        try check(saved.id != discarded.id, "Each draft gets a new ID")
        saved.entries[0].score = "81"
        saved.notes = "New session notes"
        try replayStore.save(saved, players: replayStore.data.players)
        try check(replayStore.data.sessions == originalSessions + [saved], "Replay saves a new session")
        try check(JournalStore(url: replayURL).data.sessions == originalSessions + [saved],
                  "A reload keeps both the original and replay")

        let countStore = JournalStore(url: root.appendingPathComponent("count.json"))
        func countLabel() -> String {
            SessionHistoryCount.accessibilityLabel(for: countStore.data.sessions.count)
        }
        try check(countLabel() == "0 logged sessions", "Empty journal shows zero sessions")
        try countStore.save(source, players: [friend])
        try check(countLabel() == "1 logged session", "Singular session label")
        let secondPlay = source.playAgainDraft()
        try countStore.save(secondPlay, players: [])
        try check(countLabel() == "2 logged sessions", "Repeat sessions count independently")
        try check(PlayerStats.calculate(countStore.me.id, sessions: countStore.data.sessions).played == 0,
                  "Total session count includes sessions without Me")
        try countStore.deleteSession(secondPlay.id)
        try check(countLabel() == "1 logged session", "Removing a record restores the singular count")
        try countStore.deleteSession(source.id)
        try check(countLabel() == "0 logged sessions", "Removing the last record restores zero")
        print("PASS: Play Again saves separately; profile counts track all records")

        print("PASS: store initialization, lookup, append/edit, player deduplication, photo persistence/removal, rename, reopen, corrupt-file protection, failed-write rollback")
        print("PASS: analytics captures source and scoring format for opted-in new saves, excluding edits and failed saves")
        let cases: [(String, (URL) async throws -> Void)] = [
            ("migration and idempotent retry", SyncStorageScenarios.migrationAndRetry),
            ("deterministic conflicts and deletions", SyncStorageScenarios.conflictsAndDeletions),
            ("ordered gallery, older clients and offline edits", SyncStorageScenarios.gallerySync),
            ("photo limit conflict and recovery", SyncStorageScenarios.galleryCapacityConflict),
            ("sign-out, account switching, disconnection and in-flight cancellation", SyncStorageScenarios.accountIsolation)
        ]
        for (name, test) in cases {
            let directory = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await test(directory)
            print("PASS: sync \(name)")
        }
    }

    private final class ConsentDefaults: UserDefaults {
        private var values: [String: Any] = [:]

        override func string(forKey defaultName: String) -> String? { values[defaultName] as? String }
        override func bool(forKey defaultName: String) -> Bool { values[defaultName] as? Bool ?? false }
        override func set(_ value: Bool, forKey defaultName: String) { values[defaultName] = value }
        override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    }

    private final class BufferedAnalyticsSink: AnalyticsSink {
        private(set) var events: [ProductEvent] = []
        private(set) var writeFailures: [JournalWriteOperation] = []
        private(set) var stops = 0
        private(set) var syncFailures: [String] = []
        private(set) var catalogFailures: [CatalogFailure] = []

        func captureCatalogFailure(_ failure: CatalogFailure) { catalogFailures.append(failure) }

        func capture(_ event: ProductEvent) { events.append(event) }
        func captureWriteFailure(_ operation: JournalWriteOperation) { writeFailures.append(operation) }
        func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {
            syncFailures.append(code.rawValue + ":" + step.rawValue)
        }
        func stopAndDiscard() {
            stops += 1
            events.removeAll()
            writeFailures.removeAll()
            syncFailures.removeAll()
            catalogFailures.removeAll()
        }
    }

    @MainActor
    private static func testAnalyticsConsent(in root: URL) async throws {
        var sinks: [BufferedAnalyticsSink] = []
        func makeSink() -> any AnalyticsSink {
            let sink = BufferedAnalyticsSink()
            sinks.append(sink)
            return sink
        }

        let freshDefaults = ConsentDefaults()
        let fresh = AnalyticsConsent(defaults: freshDefaults, makeSink: makeSink)
        try check(fresh.choice == .unprompted && !fresh.isSharing, "New installs start off and can show the prompt")
        try check(fresh.recordPromptShown(), "A first presentation records the prompt")
        let quitWithoutChoice = AnalyticsConsent(defaults: freshDefaults, makeSink: makeSink)
        try check(quitWithoutChoice.choice == .shown && !quitWithoutChoice.isSharing,
                  "Leaving or quitting at the prompt keeps sharing off and remembers the presentation")
        try check(!quitWithoutChoice.recordPromptShown(), "The prompt can be shown only once")

        let legacyDefaults = ConsentDefaults()
        legacyDefaults.set(true, forKey: ProductAnalytics.preferenceKey)
        let upgrade = AnalyticsConsent(defaults: legacyDefaults, makeSink: makeSink)
        try check(upgrade.choice == .unprompted && !upgrade.isSharing, "Legacy opt-in cannot grant expanded consent")
        try check(upgrade.recordPromptShown(), "Legacy opt-in still gets the prompt")
        upgrade.setSharing(false)
        let consent = AnalyticsConsent(defaults: legacyDefaults, makeSink: makeSink)
        try check(consent.choice == .declined && !consent.recordPromptShown(), "A decline survives relaunch")

        let analytics = ProductAnalytics(consent: consent)
        let store = JournalStore(url: root.appendingPathComponent("consent.json"), analytics: analytics)
        let unwritable = JournalStore(url: root.appendingPathComponent("missing/diagnostics.json"), analytics: analytics)
        let session = GameSession(game: "Synthetic private title", notes: "Synthetic private notes")
        analytics.capture(.playAgainUsed)
        try store.save(session, players: [])
        try expectFailure { try unwritable.save(session, players: []) }
        try expectFailure { try unwritable.renameMe("Synthetic private name") }
        try check(!consent.captureSyncFailure(.creatorMissing, step: .listChanges), "Sync failures are dropped before consent")
        consent.captureCatalogFailure(.init(.transport))
        try check(sinks.isEmpty, "Successful and failed journal actions never initialize analytics while opted out")

        consent.setSharing(true)
        consent.setSharing(true)
        try check(consent.isSharing && sinks.count == 1, "Affirmative consent starts one sink")
        let sink = sinks[0]
        analytics.capture(.playAgainUsed)
        let replay = session.playAgainDraft()
        try store.save(replay, players: [], creationSource: .playAgain)
        try store.save(replay, players: [], creationSource: .playAgain)
        try expectFailure { try unwritable.save(session, players: []) }
        try expectFailure { try unwritable.renameMe("Synthetic private name") }
        try check(sink.events == [.playAgainUsed, .sessionCreated(source: .playAgain, scoreMode: .single)],
                  "The sink gets one event per action and one creation per successful insert")
        try check(consent.captureSyncFailure(.creatorMissing, step: .listChanges), "Consent enables handled sync errors")
        try check(sink.syncFailures == ["CK-CREATOR-MISSING:list_changes"], "Sync error uses only allowlisted diagnostic and step")
        let catalog = BGDBClient(report: consent.captureCatalogFailure) { _ in
            throw URLError(.timedOut)
        }
        _ = await catalog.suggestions(for: session.game)
        try check(sink.catalogFailures == [.init(.transport)], "Only a consented catalog failure reaches the sink")
        try check(sink.writeFailures == [.saveSession, .renameProfile],
                  "Handled write failures contain only the allowlisted operation")

        let cloud = SyntheticJournalCloud()
        let sync = JournalSync(store: store, cloud: cloud)
        try await sync.turnOn(expectedAccount: nil)
        cloud.accountError = .diagnostic(.creatorMismatch)
        await sync.refresh()
        await sync.refresh()
        try check(sink.syncFailures.count == 2 && sink.syncFailures.last == "CK-CREATOR-MISMATCH:verify_account",
                  "Repeated sync errors are reported once per failure episode")
        cloud.accountError = nil
        await sync.refresh()
        try check(sync.status == .upToDate, "Synthetic sync recovers")
        cloud.accountError = .diagnostic(.creatorMismatch)
        await sync.refresh()
        try check(sink.syncFailures.count == 3, "A failure after recovery is a new episode")

        consent.setSharing(false)
        consent.setSharing(false)
        analytics.capture(.playAgainUsed)
        try expectFailure { try unwritable.renameMe("Synthetic private name") }
        try check(!consent.captureSyncFailure(.creatorMismatch, step: .listChanges), "Withdrawal blocks sync errors")
        _ = await catalog.suggestions(for: session.game)
        try check(sink.catalogFailures.isEmpty, "Withdrawal discards and blocks catalog failures")
        try check(sink.stops == 1 && sink.events.isEmpty && sink.writeFailures.isEmpty && sink.syncFailures.isEmpty,
                  "Withdrawal discards buffered captures and stops both product and diagnostic capture")

        let relaunch = AnalyticsConsent(defaults: legacyDefaults, makeSink: makeSink)
        try check(!relaunch.isSharing && sinks.count == 1, "Withdrawal prevents startup on relaunch")
        relaunch.setSharing(true)
        try check(sinks.count == 2 && sinks[1].events.isEmpty && sinks[1].writeFailures.isEmpty,
                  "Re-enabling starts a fresh sink without withdrawn captures")
        let returnWhileSharing = AnalyticsConsent(defaults: legacyDefaults, makeSink: makeSink)
        try check(returnWhileSharing.isSharing && sinks.count == 3 && !returnWhileSharing.recordPromptShown(),
                  "Returning with expanded consent starts the sink without a prompt")
        print("PASS: expanded consent, legacy migration, one-time presentation, mock withdrawal and sanitized write failures")
    }

    @MainActor
    static func testScoringPersistence(at url: URL) throws {
        let legacy = """
        {
          "players": [
            {"id":"00000000-0000-0000-0000-000000000001","name":"Nora Flint","isMe":true},
            {"id":"00000000-0000-0000-0000-000000000002","name":"Ellis Reed","isMe":false},
            {"id":"00000000-0000-0000-0000-000000000003","name":"Juno Vale","isMe":false}
          ],
          "sessions": [{
            "id":"00000000-0000-0000-0000-000000000004","game":"Synthetic legacy game","date":780000000,"rating":0,"notes":"",
            "entries": [
              {"id":"00000000-0000-0000-0000-000000000005","playerID":"00000000-0000-0000-0000-000000000001","score":"17","isWinner":true},
              {"id":"00000000-0000-0000-0000-000000000006","playerID":"00000000-0000-0000-0000-000000000002","score":"7","isWinner":false},
              {"id":"00000000-0000-0000-0000-000000000007","playerID":"00000000-0000-0000-0000-000000000003","score":"","isWinner":false}
            ]
          }]
        }
        """
        try Data(legacy.utf8).write(to: url)
        let store = JournalStore(url: url)
        try check(store.error == nil && store.data.sessions.count == 1, "Open a journal written before score breakdowns")
        var session = store.data.sessions[0]
        try check(session.scoreFormat == .single && session.scoreCategories.isEmpty, "Legacy sessions default to Single score without categories")
        try check(session.entries.allSatisfy { $0.subtotals.isEmpty }, "Legacy entries start without subtotals")
        try check(session.entries.map(\.score) == ["17", "7", ""], "Legacy scores retain their stored text and blanks")
        try check(session.entries.map { session.finalScore(for: $0) } == ["17", "7", nil], "Legacy single scores format correctly")
        try check(session.entries.map(\.isWinner) == [true, false, false], "Legacy manual winner is preserved")

        let buildings = ScoreCategory(name: "Buildings")
        let milestones = ScoreCategory(name: "Milestones")
        let penalties = ScoreCategory(name: "Penalties")
        session.scoreFormat = .breakdown
        session.scoreCategories = [buildings, milestones, penalties]
        session.entries[0].subtotals = [buildings.id: "36", milestones.id: "0", penalties.id: "-4"]
        session.entries[1].subtotals = [buildings.id: "41", penalties.id: "-4"]
        try store.save(session, players: [])
        let breakdownStore = JournalStore(url: url)
        try check(breakdownStore.data.sessions == [session], "Reopen the selected breakdown, single scores, raw subtotals and winners")
        var reopened = breakdownStore.data.sessions[0]
        try check(reopened.entries.map { reopened.finalScore(for: $0) } == ["32", "37", nil], "Each player's total uses only their subtotals")
        try check(reopened.entries.map(\.isWinner) == [true, false, false], "A higher total does not change the manual winner")

        reopened.scoreFormat = .single
        reopened.entries[0].score = "71"
        reopened.entries[1].isWinner = true
        reopened.scoreCategories[0].name = "Structures"
        try breakdownStore.save(reopened, players: [])
        let singleStore = JournalStore(url: url)
        try check(singleStore.data.sessions == [reopened], "Reopen the edited single scores and co-winners with the inactive breakdown intact")
        session = singleStore.data.sessions[0]
        try check(session.entries.map { session.finalScore(for: $0) } == ["71", "7", nil], "Single format displays the edited scores")
        session.scoreFormat = .breakdown
        try check(session.entries[0].subtotals == [buildings.id: "36", milestones.id: "0", penalties.id: "-4"],
                  "Switching back restores the exact positive, zero and negative subtotal text after renaming")
        try check(session.entries.map { session.finalScore(for: $0) } == ["32", "37", nil], "Switching back restores the breakdown totals")

        session.removeScoreCategory(penalties.id)
        try check(session.entries.allSatisfy { $0.subtotals[penalties.id] == nil }, "Removal clears the category for every player")
        try check(session.entries.map { session.finalScore(for: $0) } == ["36", "41", nil], "Removal recomputes only the affected totals")
        let removedEntry = session.entries.remove(at: 1)
        try singleStore.save(session, players: [])
        let afterRemoval = JournalStore(url: url)
        try check(afterRemoval.data.sessions == [session], "Reopen the remaining scores after removing a category and player")
        try check(afterRemoval.data.players == store.data.players, "Removing an entry leaves the player in the roster")
        try check(afterRemoval.data.sessions[0].entries.allSatisfy { $0.playerID != removedEntry.playerID }, "The removed player and both scores stay out of the session")
        try check(afterRemoval.data.sessions[0].entries.map(\.score) == ["71", ""], "Removing scores preserves other players' single scores")
        print("PASS: legacy decoding, both scoring formats, manual winners, and score removal survive reopening")
    }
}
