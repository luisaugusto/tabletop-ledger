#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        guard let encoded = environment["TABLETOP_LEDGER_TEST_JOURNAL"] else { return nil }
        guard let id = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"].flatMap(UUID.init(uuidString:)),
              let bytes = Data(base64Encoded: encoded) else {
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
            let store = JournalStore(url: url)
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
