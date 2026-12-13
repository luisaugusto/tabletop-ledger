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
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw Failure(description: "Supply a scratch directory inside this checkout")
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        var events: [ProductEvent] = []
        let analytics = ProductAnalytics { events.append($0) }
        var writeFailures: [JournalDiagnostics.Operation] = []
        let diagnostics = JournalDiagnostics { writeFailures.append($0) }
        let url = root.appendingPathComponent("synthetic.json")
        let store = JournalStore(url: url, analytics: analytics, diagnostics: diagnostics)
        try check(store.error == nil && store.data.sessions.isEmpty, "New journal starts empty")
        try check(store.data.players.count == 1 && store.me.isMe, "New journal includes Me")
        try check(!FileManager.default.fileExists(atPath: url.path), "Opening does not create a journal")
        try check(events.isEmpty, "Opening a journal does not capture analytics")
        try check(store.name(UUID()) == "Unknown player", "Missing player lookup is safe")

        let me = store.me
        let friend = Player(name: "Synthetic Alex")
        var session = GameSession(
            game: "Synthetic game", date: Date(timeIntervalSince1970: 1_700_000_000),
            entries: [Entry(playerID: me.id, score: "42", isWinner: true),
                      Entry(playerID: friend.id, score: "37")],
            rating: 4, notes: "Synthetic notes", photo: Data([0x01, 0x02, 0x03])
        )
        try store.save(session, players: [me, friend, friend])
        try check(store.data.players == [me, friend], "Save deduplicates players by identity")
        try check(store.name(friend.id) == friend.name, "Saved player lookup")
        try check(store.data.sessions == [session], "Save appends a new session")
        try check(events == [.sessionCreated(source: .manual)], "A new save captures one manual creation")
        let reopened = JournalStore(url: url)
        try check(reopened.error == nil, "Saved journal can be reopened")
        try check(reopened.data.players == store.data.players, "Players survive reopening")
        try check(reopened.data.sessions == [session], "All session fields and photo survive reopening")

        session.game = "Synthetic edited game"
        session.entries[1].isWinner = true
        session.photo = nil
        try store.save(session, players: [friend])
        try check(events == [.sessionCreated(source: .manual)], "An edit does not capture a creation")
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
            let corrupt = JournalStore(url: corruptURL, analytics: analytics, diagnostics: diagnostics)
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
        try check(writeFailures.isEmpty, "Successful saves, journal reads and protected corrupt files do not report write failures")

        let missingParentURL = root.appendingPathComponent("missing/failed-write.json")
        let unwritable = JournalStore(url: missingParentURL, analytics: analytics, diagnostics: diagnostics)
        let originalPlayers = unwritable.data.players
        try expectFailure { try unwritable.save(session, players: [friend]) }
        try expectFailure { try unwritable.renameMe("Must not persist") }
        try check(unwritable.data.players == originalPlayers && unwritable.data.sessions.isEmpty,
                  "Disk write failures do not commit in-memory changes")
        try check(!FileManager.default.fileExists(atPath: missingParentURL.path), "Failed write creates no journal")
        try check(events == [.sessionCreated(source: .manual), .sessionCreated(source: .playAgain)],
                  "Only successful creations capture events, with their original source")
        try check(writeFailures == [.saveSession, .renameProfile], "Each failed journal write reports its operation once")
        try testDiagnosticRequests(at: missingParentURL, session: session, player: friend)

        try testScoringPersistence(at: root.appendingPathComponent("scoring.json"))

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
        countStore.data.sessions.removeAll { $0.id == secondPlay.id }
        try check(countLabel() == "1 logged session", "Removing a record restores the singular count")
        countStore.data.sessions.removeAll { $0.id == source.id }
        try check(countLabel() == "0 logged sessions", "Removing the last record restores zero")
        print("PASS: Play Again saves separately; profile counts track all records")

        print("PASS: store initialization, lookup, append/edit, player deduplication, photo persistence/removal, rename, reopen, corrupt-file protection, failed-write rollback")
        print("PASS: analytics captures successful new saves with their source, excluding edits and failed saves")
        print("PASS: journal write diagnostics route allowlisted failures, respect consent, and serialize only sanitized fields")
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

    @MainActor
    private static func testDiagnosticRequests(at url: URL, session: GameSession, player: Player) throws {
        let offline = URLError(.notConnectedToInternet)
        let wrappedOffline = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: offline as NSError])
        let cancelled = CocoaError(.userCancelled)
        let interrupted = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ECANCELED) as NSError])
        for excluded in [offline, wrappedOffline, cancelled, interrupted, CancellationError()] as [Error] {
            try check(!JournalStore.isReportableWriteFailure(excluded), "Cancellation and offline errors are excluded")
        }

        var enabled = false
        var requests: [URLRequest] = []
        let diagnostics = JournalDiagnostics.postHog(projectToken: "phc_synthetic_test", appVersion: "1.2.3", appBuild: "47",
                                                     isEnabled: { enabled }) { requests.append($0) }
        let store = JournalStore(url: url, diagnostics: diagnostics)
        try expectFailure { try store.save(session, players: [player]) }
        try check(requests.isEmpty, "Diagnostics start disabled")

        enabled = true
        try check(requests.isEmpty, "Opting in does not upload earlier failures")
        try expectFailure { try store.save(session, players: [player]) }
        try expectFailure { try store.renameMe("Synthetic unsaved name") }
        try check(requests.count == 2, "Opted-in write failures send one exception each")

        enabled = false
        try expectFailure { try store.save(session, players: [player]) }
        try check(requests.count == 2, "Opting out stops new diagnostic requests")

        let invalidVersion = JournalDiagnostics.postHog(projectToken: "phc_synthetic_test", appVersion: "Synthetic invalid version",
                                                        appBuild: "1..2", isEnabled: { true }) { requests.append($0) }
        invalidVersion.captureWriteFailure(.saveSession)
        try check(requests.count == 3, "Invalid metadata still produces a report with sanitized version fields")

        var distinctIDs: Set<UUID> = []
        let expected = [("save_session", "1.2.3", "47"), ("rename_profile", "1.2.3", "47"), ("save_session", "unknown", "unknown")]
        for (request, (operation, version, build)) in zip(requests, expected) {
            try check(request.url?.absoluteString == "https://us.i.posthog.com/i/v0/e/" && request.httpMethod == "POST",
                      "The exception uses PostHog's HTTPS Capture endpoint")
            try check(request.allHTTPHeaderFields == ["Content-Type": "application/json", "User-Agent": "TabletopLedger",
                                                     "Accept-Language": "*"], "The request sets only the fixed transport headers")
            guard let body = request.httpBody,
                  let payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  var properties = payload["properties"] as? [String: Any],
                  let distinctID = properties.removeValue(forKey: "distinct_id") as? String,
                  let id = UUID(uuidString: distinctID) else {
                throw Failure(description: "Expected a serialized exception with a random identifier")
            }
            distinctIDs.insert(id)
            try check(Set(payload.keys) == ["api_key", "event", "properties"]
                      && payload["api_key"] as? String == "phc_synthetic_test"
                      && payload["event"] as? String == "$exception", "The capture envelope is an Error Tracking exception")
            let expectedProperties: [String: Any] = [
                "$exception_list": [["type": "JournalWriteError", "value": "Local journal write failed",
                                     "mechanism": ["type": "generic", "handled": true]]],
                "$exception_level": "error", "failure_code": "journal_write_failed", "operation": operation,
                "$app_version": version, "$app_build": build, "$process_person_profile": false, "$geoip_disable": true
            ]
            try check(NSDictionary(dictionary: properties).isEqual(to: expectedProperties),
                      "Exception properties and nested fields match the full diagnostic allowlist")
        }
        try check(distinctIDs.count == requests.count, "Every diagnostic request uses a fresh identifier")
    }
}
