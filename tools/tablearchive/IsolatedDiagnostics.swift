import Foundation

#if !targetEnvironment(simulator) || !DEBUG
#error("The TableArchive evaluation is only for a Debug Simulator.")
#endif

// Compile Ledger's AnalyticsConsent.swift unchanged with these test doubles
// for its inputs. The lab event cannot be constructed in the app target.
struct ProductEvent {
    let category: Failure
    let status: Int?
}
struct JournalSyncDiagnostic {}
struct JournalSyncStep {}

@MainActor final class IsolatedDiagnostics {
    typealias CaptureException = (NSError, [String: Any]) -> Void
    private let suite = "TableArchiveLab." + UUID().uuidString
    let consent: AnalyticsConsent

    init(captureException: @escaping CaptureException = { _, _ in }) {
        consent = AnalyticsConsent(defaults: UserDefaults(suiteName: suite)!) {
            Sink(captureException)
        }
    }

    func report(_ category: Failure, status: Int?) {
        consent.capture(ProductEvent(category: category, status: status))
    }

    func discardTestChoice() {
        consent.setSharing(false)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    @MainActor private final class Sink: AnalyticsSink {
        private var captureException: CaptureException?

        init(_ captureException: @escaping CaptureException) {
            self.captureException = captureException
        }

        func capture(_ event: ProductEvent) {
            var properties: [String: Any] = [
                "provider": "tablearchive", "endpoint": "items_suggest", "error_category": event.category.rawValue
            ]
            if let status = event.status { properties["http_status"] = status }
            // Mirror Ledger's handled PostHog exceptions. No underlying Error,
            // request or response is passed to this in-memory SDK substitute.
            let error = NSError(domain: "TabletopLedger.SuggestionFailure", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Game suggestions unavailable"])
            captureException?(error, properties)
        }

        func stopAndDiscard() { captureException = nil }
        func captureWriteFailure(_ operation: JournalWriteOperation) {}
        func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {}
    }
}
