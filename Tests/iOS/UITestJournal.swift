#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
    static func open() -> JournalStore? {
        let environment = ProcessInfo.processInfo.environment
        guard let encoded = environment["TABLETOP_LEDGER_TEST_JOURNAL"],
              let fixtureID = environment["TABLETOP_LEDGER_TEST_JOURNAL_ID"] else { return nil }
        guard let id = UUID(uuidString: fixtureID),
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
            let store = JournalStore(url: url)
            precondition(store.error == nil, "The UI test journal could not be decoded")
            return store
        } catch {
            preconditionFailure("Could not open the UI test journal at its scratch URL")
        }
    }
}
#endif
