import Foundation
import Observation

enum JournalWriteOperation: Equatable {
    case saveSession
    case renameProfile
}

@MainActor
protocol AnalyticsSink: AnyObject {
    func capture(_ event: ProductEvent)
    func captureWriteFailure(_ operation: JournalWriteOperation)
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep)
    func captureBGDBAutocompleteFailure(_ failure: BGDBAutocompleteFailure)
    func stopAndDiscard()
}

@MainActor @Observable
final class AnalyticsConsent {
    enum Choice: String {
        case unprompted
        case shown
        case declined
        case granted
    }

    static let preferenceKey = "expandedProductAnalyticsConsent"

    private let defaults: UserDefaults
    private let makeSink: @MainActor () -> any AnalyticsSink
    @ObservationIgnored private var sink: (any AnalyticsSink)?
    private(set) var choice: Choice

    var isSharing: Bool { choice == .granted }

    init(defaults: UserDefaults, makeSink: @escaping @MainActor () -> any AnalyticsSink) {
        self.defaults = defaults
        self.makeSink = makeSink
        // The previous two-event preference does not grant this consent.
        choice = defaults.string(forKey: Self.preferenceKey).flatMap(Choice.init(rawValue:)) ?? .unprompted
        if isSharing { sink = makeSink() }
    }

    func recordPromptShown() -> Bool {
        guard choice == .unprompted else { return false }
        save(.shown)
        return true
    }

    func setSharing(_ sharing: Bool) {
        let next: Choice = sharing ? .granted : .declined
        guard choice != next else { return }
        save(next)
        if sharing {
            sink = makeSink()
        } else {
            let previous = sink
            sink = nil
            previous?.stopAndDiscard()
        }
    }

    func capture(_ event: ProductEvent) {
        guard isSharing else { return }
        sink?.capture(event)
    }

    func captureWriteFailure(_ operation: JournalWriteOperation) {
        guard isSharing else { return }
        sink?.captureWriteFailure(operation)
    }

    @discardableResult
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) -> Bool {
        guard isSharing, let sink else { return false }
        sink.captureSyncFailure(code, step: step)
        return true
    }

    func captureBGDBAutocompleteFailure(_ failure: BGDBAutocompleteFailure) -> Bool {
        guard isSharing, let sink else { return false }
        sink.captureBGDBAutocompleteFailure(failure)
        return true
    }

    private func save(_ choice: Choice) {
        defaults.set(choice.rawValue, forKey: Self.preferenceKey)
        self.choice = choice
    }
}
