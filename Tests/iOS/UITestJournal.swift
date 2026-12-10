#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    private struct CapturedEvent: Codable {
        struct Properties: Codable {
            let source: String?
        }
        let event: String
        let properties: Properties
    }

    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        guard let encoded = environment["TABLETOP_LEDGER_TEST_JOURNAL"] else { return nil }
        guard let id = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"].flatMap(UUID.init(uuidString:)),
              let bytes = Data(base64Encoded: encoded) else {
            preconditionFailure("Invalid UI test journal fixture")
        }

        let url = URL.temporaryDirectory.appending(path: "ui-test-journal-\(id.uuidString).json")
        do {
            if environment["TABLETOP_LEDGER_VERIFY_JOURNAL"] == "1" {
                let saved = try Data(contentsOf: url)
                precondition(saved == bytes, "The UI test journal bytes changed")
            } else {
                try bytes.write(to: url, options: .atomic)
            }
            let store = JournalStore(url: url, analytics: try analytics(for: id, environment: environment))
            precondition(store.error == nil, "The UI test journal could not be decoded")
            return store
        } catch {
            preconditionFailure("Could not open the UI test journal at its scratch URL")
        }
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
            return .postHogTestProject(projectToken: token)
        default:
            return .disabled
        }
    }
}
#endif
