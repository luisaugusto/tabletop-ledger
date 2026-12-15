import Foundation

@main @MainActor enum Checks {
    static var count = 0

    static func check(_ condition: Bool, _ label: String, line: Int = #line) {
        guard condition else {
            print("FAILED at line \(line) — \(label)")
            exit(1)
        }
        count += 1
    }

    static func reply(_ code: Int = 200, _ json: String = "[]", headers: [String: String] = [:]) -> Reply {
        Reply(response: HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: code,
                                        httpVersion: nil, headerFields: headers)!, body: Data(json.utf8))
    }

    static func main() async throws {
        await inputAndCaching()
        await outOfOrder()
        await errorsAndConsent()
        try await comparison()
        print("Passed \(count) TableArchive checks on Simulator (synthetic replies, isolated telemetry).")
    }

    static func inputAndCaching() async {
        let title = "A+B & C: édition #1?"
        let request = Autocomplete.request(title)
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        check(request.httpMethod == "GET" && parts.scheme == "https" && parts.host == "tablearchive.dev"
              && parts.path == "/v1/items/suggest", "dedicated HTTPS suggestions request")
        check(parts.queryItems == [URLQueryItem(name: "q", value: title)]
              && parts.percentEncodedQuery!.contains("%2B"), "one encoded query")
        check(request.allHTTPHeaderFields == ["Accept": "application/json"] && request.httpBody == nil, "keyless GET")

        var time = Date(timeIntervalSince1970: 0)
        var calls = 0
        var policy = "private, max-age=15"
        let lookup = Autocomplete(now: { time }, report: { _, _ in check(false, "unexpected error") }) { _ in
            calls += 1
            return reply(200, #"{"suggestions":[{"name":"Everdell","type":"boardgame"}]}"#,
                         headers: ["Cache-Control": policy, "Age": "5"])
        }
        lookup.edit("E")
        lookup.edit("Ev")
        await lookup.edit("Ever")?.value
        check(calls == 1 && lookup.text == "Ever", "debounced edits, no automatic replacement")
        check(lookup.state.suggestions.first?.name == "Everdell", "decoded suggestion")
        lookup.select("Everdell")
        check(lookup.text == "Everdell" && lookup.state == .idle, "selection ends suggestions")
        await lookup.edit(" Ever ")?.value
        check(calls == 1 && lookup.text == " Ever " && lookup.milliseconds == nil, "memory hit preserves free text")
        time.addTimeInterval(10)
        policy = "max-age=60, no-store"
        await lookup.edit("Ever")?.value
        await lookup.edit("Ever")?.value
        check(calls == 3, "Age, expiry and no-store")
        check(reply(headers: ["Cache-Control": "no-cache, max-age=600"]).freshness == 0
              && reply().freshness == 0, "no implicit freshness")
        lookup.edit("  ")
        check(lookup.state == .idle && calls == 3, "blank input clears suggestions")
    }

    static func outOfOrder() async {
        var old: CheckedContinuation<Reply, Never>?
        let lookup = Autocomplete(debounce: .zero, report: { _, _ in check(false, "stale error") }) { _ in
            if old == nil { return await withCheckedContinuation { old = $0 } }
            return reply(200, #"["New"]"#)
        }
        let first = lookup.edit("Old")
        let deadline = ContinuousClock.now + .seconds(3)
        while old == nil && ContinuousClock.now < deadline { await Task.yield() }
        check(old != nil, "first request started")
        await lookup.edit("New")?.value
        old?.resume(returning: reply(200, #"["Old"]"#))
        await first?.value
        check(lookup.text == "New" && lookup.state.suggestions.map(\.name) == ["New"],
              "ignored late response from a transport that ignored cancellation")
    }

    static func errorsAndConsent() async {
        var events: [[String: Any]] = []
        let diagnostics = IsolatedDiagnostics { error, fields in
            check(error.domain == "TabletopLedger.SuggestionFailure" && error.code == 1
                  && error.userInfo.count == 1 && error.localizedDescription == "Game suggestions unavailable",
                  "sanitized exception")
            events.append(fields)
        }
        defer { diagnostics.discardTestChoice() }
        var time = Date(timeIntervalSince1970: 0)
        var next: Result<Reply, Error> = .failure(URLError(.notConnectedToInternet))
        var calls = 0
        let lookup = Autocomplete(debounce: .zero, now: { time }, report: diagnostics.report) { _ in
            calls += 1
            return try next.get()
        }
        let text = "  Sample title & test-only data  "
        func lookupOnce() async {
            await lookup.edit(text)?.value
            check(lookup.text == text && lookup.state.suggestions.isEmpty, "manual input preserved")
        }
        func verify(_ category: String, _ status: Int?) {
            var expected: [String: Any] = ["provider": "tablearchive", "endpoint": "items_suggest",
                                           "error_category": category]
            if let status { expected["http_status"] = status }
            check(events.count == 1 && NSDictionary(dictionary: events[0]).isEqual(to: expected),
                  "exact property allowlist for \(category)")
            events.removeAll()
        }
        await lookupOnce()
        check(events.isEmpty && lookup.state == .unavailable(.transport), "off before consent")
        diagnostics.consent.setSharing(true)
        await lookupOnce()
        verify("transport", nil)
        next = .failure(URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: text]))
        await lookupOnce()
        verify("transport", nil)
        next = .success(reply(503, text))
        await lookupOnce()
        verify("http", 503)
        next = .success(reply(200, #"{"unknown":"test-only body"}"#))
        await lookupOnce()
        verify("decoding", 200)

        for cancellation: Error in [CancellationError(), URLError(.cancelled)] {
            next = .failure(cancellation)
            await lookupOnce()
            check(events.isEmpty && lookup.state == .idle, "cancelled without reporting")
        }
        for empty in [reply(200, #"{"data":[]}"#), reply(204, "")] {
            next = .success(empty)
            await lookupOnce()
            check(events.isEmpty && lookup.state == .matches([]), "empty without reporting")
        }
        next = .success(reply(429, text, headers: ["Retry-After": "12"]))
        await lookupOnce()
        check(lookup.state == .unavailable(.rateLimited), "429 classification")
        check(Sample.cases[0].measure(lookup).retryAfterSeconds == 12, "report delay for a future run")
        let before = calls
        time.addTimeInterval(11)
        await lookup.edit("Other")?.value
        await lookupOnce()
        check(lookup.state == .cooldown && calls == before, "one provider-wide cooldown")
        verify("rate_limited", 429)
        time.addTimeInterval(1)
        next = .success(reply(429, "", headers: ["Retry-After": "Thu, 01 Jan 1970 00:01:00 GMT"]))
        await lookupOnce()
        check(calls == before + 1, "new request after delta delay")
        time.addTimeInterval(47)
        await lookupOnce()
        check(lookup.state == .cooldown && calls == before + 1, "HTTP-date delay")
        verify("rate_limited", 429)
        time.addTimeInterval(1)
        diagnostics.consent.setSharing(false)
        next = .success(reply(429))
        await lookupOnce()
        time.addTimeInterval(59)
        await lookupOnce()
        check(calls == before + 2 && lookup.state == .cooldown && events.isEmpty, "withdrawal and fallback delay")
    }

    static func comparison() async throws {
        check(Sample.cases.count == 9 && Set(Sample.cases.map(\.query)).count == 9, "small distinct sample")
        var body = """
            {"data":[
              {"name":"Everdell","year_published":2018,"type":"boardgame"},
              {"name":"Everdell: Newleaf","type":"boardgameexpansion"},
              {"name":"Everdell","year":"2021","edition":"Test edition","is_expansion":false},
              {"name":"Ticket to Ride: Europe"},
              {"name":"Test 5"},
              {"name":"Wingspan","type":"game"}
            ]}
            """
        var queries = [String]()
        let lookup = Autocomplete(debounce: .zero, report: { _, _ in check(false, "fixture error") }) { request in
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            queries.append(parts?.queryItems?.first?.value ?? "")
            return reply(200, body)
        }
        let reports = try await Sample.run(using: lookup, spacing: .zero)
        check(queries == Sample.cases.map(\.query), "one request per sample in order")
        check(reports[0].rank == 6 && reports[0].outcome == "outside top five", "rank beyond display limit")
        check(reports[1].rank == 1 && reports[1].topFive.count == 5 && reports[1].topFive[0].year == 2018
              && !reports[1].review.isEmpty, "duplicate editions retained in order")
        check(reports[1].topFive[2].edition == "Test edition" && reports[1].topFive[2].year == 2021,
              "edition and year retained")
        check(reports[2].rank == 2 && reports[2].topFive[1].expansion == true, "fixture expansion")
        check(reports[3].rank == 4 && !reports[3].review.isEmpty, "colon alone does not classify")
        check(reports[4].outcome == "miss" && reports[8].outcome == "unexpected matches", "miss and false positive")
        check(reports[5].milliseconds != nil && reports[5].status == 200, "timing and HTTP status available")
        let data = try JSONEncoder().encode(reports)
        let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        check(rows?.count == 9 && (rows?[2]["rank"] as? Int) == 2, "comparison JSON")
        body = #"{"items":[{"name":"Everdell: Newleaf","is_expansion":false}]}"#
        await lookup.edit("Conflict")?.value
        let conflict = Sample.cases[2].measure(lookup)
        check(conflict.rank == nil && !conflict.review.isEmpty, "wrong type is not a correct match")
        check(!Sample.cases[1].measure(lookup).review.isEmpty, "longer names flagged for review")
        body = "[]"
        await lookup.edit("No match")?.value
        check(Sample.cases[8].measure(lookup).outcome == "correctly empty", "expected no match")

        var calls = 0
        let limited = Autocomplete(debounce: .zero, report: { _, _ in }) { _ in
            calls += 1
            return reply(429, headers: ["Retry-After": "0"])
        }
        let stopped = try await Sample.run(using: limited, spacing: .zero)
        check(calls == 1 && stopped.first?.outcome == "rate_limited"
              && stopped.dropFirst().allSatisfy { $0.outcome == "skipped after 429" },
              "stop comparison on 429 even when immediately retryable")
    }
}
