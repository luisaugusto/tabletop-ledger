import Foundation

struct Sample: Encodable {
    let scenario: String
    let query: String
    let expected: String?
    let expansion: Bool

    // Keep these public title queries together so the other prototype can
    // use the same set. Never read the journal or accept input from the UI.
    static let cases: [Self] = [
        .init(scenario: "base", query: "Wingspan", expected: "Wingspan", expansion: false),
        .init(scenario: "base", query: "Everdell", expected: "Everdell", expansion: false),
        .init(scenario: "expansion", query: "Everdell: Newleaf", expected: "Everdell: Newleaf", expansion: true),
        .init(scenario: "standalone", query: "Ticket to Ride: Europe", expected: "Ticket to Ride: Europe", expansion: false),
        .init(scenario: "recent", query: "The Old King's Crown", expected: "The Old King's Crown", expansion: false),
        .init(scenario: "obscure", query: "The Mushroom Eaters", expected: "The Mushroom Eaters", expansion: false),
        .init(scenario: "prefix", query: "wings", expected: "Wingspan", expansion: false),
        .init(scenario: "typo", query: "wingspn", expected: "Wingspan", expansion: false),
        .init(scenario: "no match", query: "zzqvledgernomatch7391", expected: nil, expansion: false)
    ]

    struct Measurement: Encodable {
        let sample: Sample
        let status: Int?
        let milliseconds: Double?
        var retryAfterSeconds: TimeInterval?
        var topFive: [Suggestion] = []
        var rank: Int?
        var outcome: String
        var review: [String] = []
    }

    @MainActor static func run(using lookup: Autocomplete, spacing: Duration = .milliseconds(1500)) async throws -> [Measurement] {
        var results: [Measurement] = []
        for sample in cases {
            if lookup.status == 429 {
                results.append(Measurement(sample: sample, status: nil, milliseconds: nil, outcome: "skipped after 429"))
                continue
            }
            if !results.isEmpty { try await Task.sleep(for: spacing) }
            try Task.checkCancellation()
            await lookup.edit(sample.query)?.value
            results.append(sample.measure(lookup))
        }
        return results
    }

    @MainActor func measure(_ lookup: Autocomplete) -> Measurement {
        var result = Measurement(sample: self, status: lookup.status, milliseconds: lookup.milliseconds,
                                 outcome: "skipped")
        switch lookup.state {
        case .unavailable(let failure):
            result.outcome = failure.rawValue
            result.retryAfterSeconds = lookup.retryAfterSeconds
        case .matches(let rows):
            result.topFive = Array(rows.prefix(5))
            guard let expected else {
                result.outcome = rows.isEmpty ? "correctly empty" : "unexpected matches"
                return result
            }
            let matches = rows.indices.filter {
                rows[$0].name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(expected) == .orderedSame
            }
            if matches.count > 1 { result.review.append("Same name more than once. Check edition and year.") }
            if matches.isEmpty && rows.contains(where: { $0.name.localizedCaseInsensitiveContains(expected) }) {
                result.review.append("Only longer names matched. Check for an expansion or another edition.")
            }
            if matches.contains(where: { rows[$0].expansion == !expansion }) {
                result.review.append("Name matched with conflicting base/expansion metadata.")
            }
            if let index = matches.first(where: { rows[$0].expansion == expansion })
                ?? matches.first(where: { rows[$0].expansion == nil }) {
                result.rank = index + 1
                result.outcome = index < 5 ? "hit" : "outside top five"
                if rows[index].expansion == nil {
                    result.review.append("Title only. Base/expansion distinction unverified.")
                }
            } else {
                result.outcome = "miss"
            }
        case .idle, .waiting, .cooldown:
            break
        }
        return result
    }
}

#if LIVE_COMPARISON
// Only the explicit comparison binary has a network transport.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@main enum Comparison {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let diagnostics = IsolatedDiagnostics()
        let lookup = Autocomplete(report: diagnostics.report) { request in
            let (body, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return Reply(response: http, body: body)
        }
        let results = try await Sample.run(using: lookup)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(results), as: UTF8.self))
    }
}
#endif
