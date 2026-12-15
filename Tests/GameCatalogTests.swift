import Foundation

@MainActor
extension StoreTests {
    private static let sample = """
    {"data":[
        {"kind":"family","name":"Dune"},
        {"kind":"expansion","id":1,"name":"Parks Europe"},
        {"kind":"game","id":"a","name":"Dune","yearPublished":2019},
        {"kind":"other"},
        {"kind":"game","id":"b","name":"Dune","yearPublished":1979},
        {"kind":"game","id":"b","name":"Duplicate ID"},
        {"kind":"game","id":42,"name":"Dune","yearPublished":"1984"},
        {"kind":"game","id":"c","name":"Standalone Cards","yearPublished":null},
        {"kind":"game","id":"d","name":"Fifth"},
        {"kind":"game","id":"e","name":"Sixth"}
    ]}
    """

    private static func response(_ request: URLRequest, _ body: String, status: Int = 200,
                                 headers: [String: String] = [:]) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                         httpVersion: "HTTP/1.1", headerFields: headers)!)
    }

    // Suspend a mock clock or a transport until the test explicitly resumes it.
    // Deliberately ignore cancellation to exercise the late-completion guards.
    @MainActor
    private final class Gate {
        private var blocked: CheckedContinuation<Void, Never>?
        private var observer: CheckedContinuation<Void, Never>?

        func pause() async {
            await withCheckedContinuation {
                blocked = $0
                observer?.resume()
                observer = nil
            }
        }

        func waitUntilPaused() async {
            if blocked == nil { await withCheckedContinuation { observer = $0 } }
        }

        func resume() {
            blocked?.resume()
            blocked = nil
        }
    }

    static func testGameCatalog(in root: URL) async throws {
        let matches = try await testTitleSearch()
        try await testShortTitle(in: root)
        try await testCachingAndRateLimits()
        try await testFailuresAndManualEntry(in: root)
        try await testCatalogPersistence(matches, in: root)
    }

    private static func testTitleSearch() async throws -> [GameTitleSuggestion] {
        var calls: [URLRequest] = []
        var failures: [CatalogFailure] = []
        var sleeps: [Duration] = []
        let clock = Gate()
        let late = Gate()
        let search = GameTitleSearch { duration in
            sleeps.append(duration)
            await clock.pause()
        }
        let client = BGDBClient(report: { failures.append($0) }) { request in
            calls.append(request)
            if calls.count == 1 {
                await late.pause()
                return response(request, #"{"data":[{"kind":"game","id":"old","name":"Old"}]}"#)
            }
            return response(request, sample)
        }

        search.update("Dun", catalog: client)
        let cancelled = search.pending
        await clock.waitUntilPaused()
        search.update("", catalog: client)
        clock.resume()
        await cancelled?.value
        try check(cancelled?.isCancelled == true && calls.isEmpty, "Clearing cancels the timer")

        search.update("Parks Europe", catalog: client)
        let first = search.pending
        await clock.waitUntilPaused()
        try check(calls.isEmpty, "No request before debounce expires")
        clock.resume()
        await late.waitUntilPaused()
        search.update("  Dun + & #\n", catalog: client)
        await clock.waitUntilPaused()
        try check(calls.count == 1 && first?.isCancelled == true, "Changing the query cancels the in-flight request")
        clock.resume()
        await search.pending?.value
        try check(sleeps == Array(repeating: .milliseconds(300), count: 3), "Debounce every eligible edit")
        try check(calls.count == 2, "One request per settled query, no detail requests")
        let request = calls[1]
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        try check(request.httpMethod == "GET" && parts.scheme == "https" && parts.host == "api.theboardgamedb.com"
                  && parts.path == "/v1/suggest" && request.allHTTPHeaderFields?.isEmpty != false,
                  "Only the keyless suggestion endpoint is used")
        try check(parts.queryItems == [URLQueryItem(name: "q", value: "Dun + & #"), URLQueryItem(name: "limit", value: "10")]
                  && parts.percentEncodedQuery?.contains("%2B") == true, "Bounded, trimmed and escaped query")
        let games = search.matches
        try check(games.map(\.label) == ["Dune (2019)", "Dune (1979)", "Dune (1984)", "Standalone Cards", "Fifth"],
                  "Filter non-games before limiting, retain each edition and omit missing years")
        try check(games.compactMap(\.bgdb?.id) == ["a", "b", "42", "c", "d"], "Preserve stable IDs in provider order")
        late.resume()
        await first?.value
        try check(search.matches == games && failures.isEmpty, "A late response cannot replace results or cause a failure")

        search.update("Another", catalog: client)
        let pending = search.pending
        await clock.waitUntilPaused()
        try check(search.matches.isEmpty, "An edit clears the old choices immediately")
        search.cancel()
        clock.resume()
        await pending?.value
        try check(pending?.isCancelled == true && calls.count == 2, "Ending entry cancels pending work")
        print("PASS: deterministic title debounce, cancellation, stale response, request and BGDB filtering")
        return games
    }

    private static func testShortTitle(in root: URL) async throws {
        var queries: [String] = []
        let client = BGDBClient(report: { _ in }) { request in
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            queries.append(parts.queryItems?.first { $0.name == "q" }?.value ?? "")
            return response(request, #"{"data":[{"kind":"game","id":"go-1","name":"Go","yearPublished":null}]}"#)
        }
        let search = GameTitleSearch { _ in }
        search.update("  G\n", catalog: client)
        await search.pending?.value
        try check(search.pending == nil && queries.isEmpty, "One trimmed character schedules no lookup")
        search.update("  Go\n", catalog: client)
        await search.pending?.value
        try check(queries == ["Go"], "Two trimmed characters trigger one catalog query")
        try check(search.matches.map(\.label) == ["Go"], "A result without a year shows just the title")

        let url = root.appendingPathComponent("short-title.json")
        let store = JournalStore(url: url)
        var session = GameSession(entries: [Entry(playerID: store.me.id)])
        session.selectGame(search.matches[0])
        try store.save(session, players: [])
        let saved = JournalStore(url: url).data.sessions.first
        try check(saved?.game == "Go" && saved?.bgdb == BGDBReference(id: "go-1", yearPublished: nil),
                  "Reopening preserves the selected ID without a publication year")
        print("PASS: one-character skip, trimmed two-character search and linked yearless save")
    }

    private static func testCachingAndRateLimits() async throws {
        var now = Date(timeIntervalSince1970: 0)
        var headers = ["Cache-Control": "public, max-age=10", "Age": "2"]
        var status = 200
        var calls = 0
        var failures: [CatalogFailure] = []
        let client = BGDBClient(now: { now }, report: { failures.append($0) }) { request in
            calls += 1
            return response(request, sample, status: status, headers: headers)
        }
        _ = await client.suggestions(for: "  D  ")
        try check(calls == 0, "The client also rejects short queries")
        let games = await client.suggestions(for: " Dune ")
        now.addTimeInterval(7)
        let cached = await client.suggestions(for: "Dune")
        try check(!games.isEmpty && cached == games && calls == 1, "Reuse explicitly fresh suggestions")
        now.addTimeInterval(1)
        headers = ["Cache-Control": "max-age=30, NO-STORE"]
        _ = await client.suggestions(for: "Dune")
        _ = await client.suggestions(for: "Dune")
        try check(calls == 3, "Response age affects expiry and no-store prevents reuse")

        status = 429
        headers = ["Retry-After": "7"]
        _ = await client.suggestions(for: "Dune")
        now.addTimeInterval(6)
        _ = await client.suggestions(for: "Parks Europe")
        let limited = CatalogFailure(.rateLimited, status: 429)
        try check(calls == 4 && failures == [limited], "One failure per cooldown across different titles")
        now.addTimeInterval(1)
        headers = ["Retry-After": "Thu, 01 Jan 1970 00:00:30 GMT"]
        _ = await client.suggestions(for: "Parks")
        now.addTimeInterval(14)
        _ = await client.suggestions(for: "Another")
        try check(calls == 5 && failures == [limited, limited], "A new cooldown honors an HTTP date")
        now.addTimeInterval(1)
        status = 200
        headers = [:]
        let recovered = await client.suggestions(for: "Dune")
        try check(calls == 6 && recovered == games, "Requests resume at Retry-After")
        print("PASS: BGDB cache freshness, no-store and both Retry-After formats")
    }

    private static func testFailuresAndManualEntry(in root: URL) async throws {
        var failures: [CatalogFailure] = []
        var attempt = 0
        let client = BGDBClient(report: { failures.append($0) }) { request in
            attempt += 1
            switch attempt {
            case 1: throw URLError(.notConnectedToInternet)
            case 2: return response(request, "private response", status: 503)
            case 3: return response(request, #"{"data":[{"kind":"game","name":"Missing ID"}]}"#)
            case 4: throw URLError(.cancelled)
            case 5: return response(request, #"{"data":[]}"#)
            default: return response(request, #"{"data":[{"kind":"expansion","name":"Parks Europe"}]}"#)
            }
        }
        let url = root.appendingPathComponent("manual-titles.json")
        let store = JournalStore(url: url)
        var manual = GameSession(entries: [Entry(playerID: store.me.id)])
        for index in 1...6 {
            manual.game = "Synthetic typed name \(index)"
            let results = await client.suggestions(for: manual.game)
            try check(results.isEmpty, "Failures and empty results leave the field available")
            try store.save(manual, players: [])
            try check(JournalStore(url: url).data.sessions == [manual] && manual.bgdb == nil,
                      "Unlinked text survives saving and reopening after every lookup outcome")
        }
        try check(failures == [.init(.transport), .init(.http, status: 503), .init(.decoding, status: 200)],
                  "Cancellations, no matches and expansion-only results are silent")
        var properties = failures[1].properties
        properties["url"] = "private"
        properties["q"] = manual.game
        let safe = CatalogFailure.sanitizedProperties(properties)
        try check(safe.count == 4 && safe["provider"] as? String == "bgdb" && safe["endpoint"] as? String == "suggest"
                  && safe["failure_category"] as? String == "http" && safe["http_status"] as? Int == 503,
                  "Diagnostic includes only fixed labels, category and HTTP status")
        properties["failure_category"] = manual.game
        try check(CatalogFailure.sanitizedProperties(properties).isEmpty && failures[0].properties.count == 3,
                  "Reject arbitrary diagnostics and omit unavailable status")
        print("PASS: offline, HTTP, decoding, cancellation, empty results, sanitized diagnostics and free-text saves")
    }

    private static func testCatalogPersistence(_ games: [GameTitleSuggestion], in root: URL) async throws {
        let url = root.appendingPathComponent("linked.json")
        let store = JournalStore(url: url)
        var selected = GameSession(entries: [Entry(playerID: store.me.id)])
        selected.selectGame(games[1])
        try store.save(selected, players: [])
        let saved = JournalStore(url: url).data.sessions.first
        try check(saved == selected && saved?.game == "Dune" && saved?.bgdb?.id == "b",
                  "Save the name and reference separately")
        try check(saved?.playAgainDraft().bgdb == games[1].bgdb, "Play Again preserves the link")

        let cloud = SyntheticJournalCloud()
        let other = JournalStore(url: root.appendingPathComponent("other.json"))
        let firstSync = JournalSync(store: store, cloud: cloud)
        let secondSync = JournalSync(store: other, cloud: cloud)
        try await firstSync.turnOn(expectedAccount: nil)
        await firstSync.refresh()
        try await secondSync.turnOn(expectedAccount: nil)
        await secondSync.refresh()
        try check(firstSync.status == .upToDate && secondSync.status == .upToDate &&
                  other.data.sessions.first?.bgdb == selected.bgdb, "The link survives simulated sync")

        let legacy = GameSession(game: selected.game, date: selected.date)
        var newer = legacy
        newer.selectGame(games[0])
        let recent = GameSession.recentTitles(in: [selected, selected, legacy, newer], matching: "dune")
        try check(recent == [games[1], GameTitleSuggestion(name: "Dune", bgdb: nil), games[0]],
                  "Recents keep different editions and unlinked historical titles separate")
        var draft = GameSession()
        draft.selectGame(recent[0])
        try check(draft.bgdb == selected.bgdb, "A recent selection copies its exact link")
        draft.selectGame(recent[1])
        try check(draft.bgdb == nil, "Selecting identical unlinked text clears the link")
        draft.selectGame(recent[2])
        draft.game = ""
        try check(draft.bgdb == nil, "Clearing a title drops the link")
        selected.game = "Typed edit"
        selected.game = "Dune"
        try store.save(selected, players: [])
        await firstSync.refresh()
        await secondSync.refresh()
        try check(selected.bgdb == nil && other.data.sessions.first?.bgdb == nil && other.data.sessions.count == 1,
                  "Typing the same name again cannot resurrect a stale link locally or in sync")
        print("PASS: linked saves, recents, manual edits, Play Again and synthetic sync")
    }
}
