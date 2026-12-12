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
        guard let journal = environment["TABLETOP_LEDGER_TEST_JOURNAL"] else { return nil }

        let journalID = UUID(uuidString: journal)
        #if targetEnvironment(simulator)
        if let fixtureID = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] {
            guard let id = UUID(uuidString: fixtureID),
                  let bytes = Data(base64Encoded: journal) else {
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
                let store = JournalStore(url: url)
                precondition(store.error == nil, "The UI test journal could not be decoded")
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
}
#endif
