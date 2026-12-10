#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        guard let journal = environment["TABLETOP_LEDGER_TEST_JOURNAL"] else { return nil }

        // Launches without an ID use a fresh scratch journal and may supply inline JSON.
        guard let fixtureID = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] else {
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
}
#endif
