#if DEBUG
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    #if targetEnvironment(simulator)
    static var playerContacts: PlayerContacts {
        let environment = ProcessInfo.processInfo.environment
        guard environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil ||
                environment["XCTestConfigurationFilePath"] != nil else { return .device }

        // Synthetic journals use only the names supplied by the test runner.
        let bytes = Data((environment["TABLETOP_LEDGER_TEST_CONTACTS"] ?? "[]").utf8)
        guard let names = try? JSONDecoder().decode([String].self, from: bytes) else {
            preconditionFailure("Invalid UI test Contacts fixture")
        }
        let contacts = names.enumerated().map { PlayerSearch.Contact(id: String($0.offset), name: $0.element) }
        return PlayerContacts(needsPermission: { false }, requestPermission: {}, loadNames: { contacts })
    }
    #endif

    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        let journal = environment["TABLETOP_LEDGER_TEST_JOURNAL"]

        #if targetEnvironment(simulator)
        if journal == "temporary",
           let id = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"].flatMap(UUID.init(uuidString:)) {
            let url = URL.temporaryDirectory.appending(path: "ledger-ui-test-\(id.uuidString).json")
            if let seed = environment["TABLETOP_LEDGER_TEST_JOURNAL_JSON"],
               !FileManager.default.fileExists(atPath: url.path) {
                try? Data(seed.utf8).write(to: url, options: .atomic)
            }
            return JournalStore(url: url)
        }

        if let journal, let fixtureID = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] {
            guard let id = UUID(uuidString: fixtureID),
                  let bytes = Data(base64Encoded: journal) else {
                preconditionFailure("Invalid UI test journal fixture")
            }

            let url = URL.temporaryDirectory.appending(path: "ui-test-journal-\(id.uuidString).json")
            return openFixture(bytes, at: url, verifyOnly: environment["TABLETOP_LEDGER_VERIFY_JOURNAL"] == "1") {
                try analytics(for: id, environment: environment)
            }
        }

        if let run = environment["LEDGER_UI_TEST_RUN"].flatMap(UUID.init(uuidString:)) {
            let url = URL.temporaryDirectory.appending(path: "ledger-ui-\(run.uuidString).json")
            return JournalStore(url: url)
        }

        if journal == nil, environment["XCTestConfigurationFilePath"] != nil {
            let url = URL.temporaryDirectory.appending(path: "ledger-hosted-\(UUID()).json")
            return JournalStore(url: url)
        }
        #endif

        guard let journal else { return nil }

        // A journal UUID lets persistence tests reopen the same scratch file.
        let journalID = UUID(uuidString: journal)
        let id = journalID ?? UUID()
        let url = URL.temporaryDirectory.appending(path: "test-journal-\(id.uuidString).json")
        #if targetEnvironment(simulator)
        if journalID == nil, journal != "empty", journal != "temporary" {
            return openFixture(Data(journal.utf8), at: url, verifyOnly: false)
        }
        #endif
        return JournalStore(url: url)
    }

    #if targetEnvironment(simulator)
    private static func openFixture(_ bytes: Data, at url: URL, verifyOnly: Bool,
                                    analytics: () throws -> ProductAnalytics = { .disabled }) -> JournalStore {
        do {
            if verifyOnly {
                let saved = try Data(contentsOf: url)
                precondition(saved == bytes, "The UI test journal bytes changed")
            } else {
                try bytes.write(to: url, options: .atomic)
            }
            let store = JournalStore(url: url, analytics: try analytics())
            precondition(store.error == nil, "The UI test journal could not be decoded")
            return store
        } catch {
            preconditionFailure("Could not open the UI test journal at its scratch URL")
        }
    }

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
#endif
