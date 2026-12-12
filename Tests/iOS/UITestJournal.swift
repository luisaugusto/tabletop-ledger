#if DEBUG
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        guard let journal = environment["TABLETOP_LEDGER_TEST_JOURNAL"] else { return nil }

        let journalID = UUID(uuidString: journal)
        #if targetEnvironment(simulator)
        if let fixtureID = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] {
            guard let id = UUID(uuidString: fixtureID),
                  let bytes = Data(base64Encoded: journal) else {
                preconditionFailure("Invalid UI test journal fixture")
            }

            let url = URL.temporaryDirectory.appending(path: "ui-test-journal-\(id.uuidString).json")
            let expectedCatalogIDs = environment["TABLETOP_LEDGER_VERIFY_CATALOG_IDS"]
            do {
                if environment["TABLETOP_LEDGER_VERIFY_JOURNAL"] == "1" {
                    let saved = try Data(contentsOf: url)
                    precondition(saved == bytes, "The UI test journal bytes changed")
                } else if expectedCatalogIDs == nil {
                    try bytes.write(to: url, options: .atomic)
                }
                let store = JournalStore(url: url, analytics: try analytics(for: id, environment: environment))
                precondition(store.error == nil, "The UI test journal could not be decoded")
                if let expectedCatalogIDs {
                    let expected = try JSONDecoder().decode([Int].self, from: Data(expectedCatalogIDs.utf8))
                    precondition(store.data.sessions.compactMap(\.boardGameGeekID).sorted() == expected,
                                 "The saved BoardGameGeek IDs did not match the UI test fixture")
                }
                return store
            } catch {
                preconditionFailure("Could not open the UI test journal at its scratch URL")
            }
        }

        // Inline fixtures and the empty scheme default use a fresh scratch journal.
        if journalID == nil, journal != "temporary" {
            let url = URL.temporaryDirectory.appending(path: "\(UUID()).json")
            let store = JournalStore(url: url)
            if journal != "empty" {
                do {
                    store.data = try JSONDecoder().decode(JournalData.self, from: Data(journal.utf8))
                } catch {
                    preconditionFailure("Invalid test journal: \(error)")
                }
            }
            return store
        }
        #endif

        // A journal UUID lets persistence tests reopen the same scratch file.
        let id = journalID ?? UUID()
        let url = URL.temporaryDirectory.appending(path: "test-journal-\(id).json")
        return JournalStore(url: url)
    }

    #if targetEnvironment(simulator)
    private struct CapturedEvent: Codable {
        struct Properties: Codable {
            let source: String?
        }
        let event: String
        let properties: Properties
    }

    private static func analytics(for id: UUID, environment: [String: String]) throws -> ProductAnalytics {
        switch environment["TABLETOP_LEDGER_TEST_ANALYTICS"] {
        case "record":
            let url = URL.temporaryDirectory.appending(path: "ui-test-analytics-\(id.uuidString).json")
            if let expected = environment["TABLETOP_LEDGER_VERIFY_ANALYTICS"] {
                let captured = try JSONDecoder().decode([CapturedEvent].self, from: Data(contentsOf: url))
                let events = captured.map { [$0.event, $0.properties.source].compactMap { $0 }.joined(separator: "/") }
                precondition(events == expected.split(separator: ",").map(String.init), "Unexpected synthetic analytics events")
                try FileManager.default.removeItem(at: url)
                return .disabled
            }

            var captured: [CapturedEvent] = []
            try JSONEncoder().encode(captured).write(to: url, options: .atomic)
            return .postHog(projectToken: "phc_synthetic_test") { request in
                guard let body = request.httpBody else { preconditionFailure("Missing test analytics request body") }
                do {
                    captured.append(try JSONDecoder().decode(CapturedEvent.self, from: body))
                    try JSONEncoder().encode(captured).write(to: url, options: .atomic)
                } catch {
                    preconditionFailure("Could not record the synthetic analytics event")
                }
            }
        case "posthog":
            guard let token = environment["TABLETOP_LEDGER_POSTHOG_TEST_PROJECT_TOKEN"],
                  token.hasPrefix("phc_"), token.count > 4 else { return .disabled }
            return .postHogProject(projectToken: token)
        default:
            return .disabled
        }
    }
    #endif
}

private actor CatalogStub {
    private var requests: [String: Int] = [:]

    func search(_ query: String) async throws -> [BoardGameGeekMatch] {
        let key = query.lowercased()
        switch key {
        case "kiteworks", "kiteworks harbor":
            var matches = [
                BoardGameGeekMatch(id: 9_100_001, title: "Kiteworks Harbor", year: 2026),
                BoardGameGeekMatch(id: 9_100_002, title: "Kiteworks Harbor", year: 2011),
            ]
            if key == "kiteworks" {
                matches.append(BoardGameGeekMatch(id: 9_100_003, title: "Kiteworks and the Storm Over Tern Island", year: nil))
            }
            return matches
        case "slow", "focus":
            requests[key, default: 0] += 1
            if requests[key] == 1 {
                // Let the first response arrive even if its requesting task was cancelled.
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 7) { continuation.resume() }
                }
                return [BoardGameGeekMatch(id: 9_100_004, title: "Stale response", year: nil)]
            }
            return [BoardGameGeekMatch(id: 9_100_005, title: "Current response", year: nil)]
        case "pending":
            try await Task.sleep(for: .seconds(30))
            return []
        case "offline":
            throw URLError(.notConnectedToInternet)
        default:
            return []
        }
    }
}

enum UITestCatalog {
    static func stub() -> BoardGameGeekCatalog {
        let stub = CatalogStub()
        return BoardGameGeekCatalog(logo: nil, search: { try await stub.search($0) })
    }
}
#endif
