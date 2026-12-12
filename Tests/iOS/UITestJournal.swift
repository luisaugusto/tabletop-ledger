#if DEBUG
import Foundation

/// Selects a scratch journal when the UI test runner supplies a fixture.
@MainActor
enum UITestJournal {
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
            return openFixture(bytes, at: url, verifyOnly: environment["TABLETOP_LEDGER_VERIFY_JOURNAL"] == "1")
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
    private static func openFixture(_ bytes: Data, at url: URL, verifyOnly: Bool) -> JournalStore {
        do {
            if verifyOnly {
                let saved = try Data(contentsOf: url)
                precondition(saved == bytes, "The UI test journal bytes changed")
            } else {
                try bytes.write(to: url, options: .atomic)
            }
        } catch {
            preconditionFailure("Could not open the UI test journal at its scratch URL")
        }
        let store = JournalStore(url: url)
        precondition(store.error == nil, "The UI test journal could not be decoded")
        return store
    }
    #endif
}
#endif
