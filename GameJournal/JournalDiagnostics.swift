import Foundation

struct JournalDiagnostics {
    enum Operation: String, Encodable {
        case saveSession = "save_session"
        case renameProfile = "rename_profile"
    }

    static let preferenceKey = "shareOptionalDiagnostics"
    static let disabled = JournalDiagnostics { _ in }

    let cancelPendingRequests: @MainActor () -> Void
    let captureWriteFailure: @MainActor (Operation) -> Void

    init(cancelPendingRequests: @escaping @MainActor () -> Void = {},
         captureWriteFailure: @escaping @MainActor (Operation) -> Void) {
        self.cancelPendingRequests = cancelPendingRequests
        self.captureWriteFailure = captureWriteFailure
    }

    static func postHog(projectToken: String, appVersion: String?, appBuild: String?,
                        isEnabled: @escaping @MainActor () -> Bool,
                        cancelPendingRequests: @escaping @MainActor () -> Void = {},
                        send: @escaping @MainActor (URLRequest) -> Void) -> Self {
        let version = sanitizedVersion(appVersion)
        let build = sanitizedVersion(appBuild)
        return JournalDiagnostics(cancelPendingRequests: cancelPendingRequests) { operation in
            guard isEnabled() else { return }
            let properties = PostHogException.Properties(operation: operation, appVersion: version, appBuild: build)
            let exception = PostHogException(apiKey: projectToken, properties: properties)
            guard let request = PostHogCapture.request(for: exception) else { return }
            send(request)
        }
    }

    @MainActor
    static func postHogProject(projectToken: String, bundle: Bundle = .main,
                               makeSession: @escaping () -> URLSession = PostHogCapture.ephemeralSession,
                               isEnabled: @escaping @MainActor () -> Bool) -> Self {
        let transport = DiagnosticTransport(makeSession: makeSession)
        return postHog(projectToken: projectToken,
                       appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                       isEnabled: isEnabled, cancelPendingRequests: transport.cancel, send: transport.send)
    }

    #if os(iOS) && !DEBUG && !targetEnvironment(simulator)
    @MainActor
    static func forProductionApp(bundle: Bundle = .main) -> Self {
        guard bundle.bundleIdentifier == ProductAnalytics.productionBundleID else { return .disabled }
        return postHogProject(projectToken: PostHogCapture.productionProjectToken, bundle: bundle) {
            UserDefaults.standard.bool(forKey: preferenceKey)
        }
    }
    #endif

    private static func sanitizedVersion(_ value: String?) -> String {
        guard let value, !value.isEmpty, value.utf8.count <= 32 else { return "unknown" }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            return "unknown"
        }
        return value
    }
}

private struct PostHogException: Encodable {
    struct Exception: Encodable {
        struct Mechanism: Encodable {
            let type = "generic"
            let handled = true
        }

        let type = "JournalWriteError"
        let value = "Local journal write failed"
        let mechanism = Mechanism()
    }

    struct Properties: Encodable {
        let distinctID = UUID().uuidString
        let processPersonProfile = false
        let geoIPDisabled = true
        let exceptionList = [Exception()]
        let exceptionLevel = "error"
        let failureCode = "journal_write_failed"
        let operation: JournalDiagnostics.Operation
        let appVersion: String
        let appBuild: String

        enum CodingKeys: String, CodingKey {
            case distinctID = "distinct_id"
            case processPersonProfile = "$process_person_profile"
            case geoIPDisabled = "$geoip_disable"
            case exceptionList = "$exception_list"
            case exceptionLevel = "$exception_level"
            case failureCode = "failure_code"
            case operation
            case appVersion = "$app_version"
            case appBuild = "$app_build"
        }
    }

    let apiKey: String
    let event = "$exception"
    let properties: Properties

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key"
        case event
        case properties
    }
}

@MainActor
private final class DiagnosticTransport {
    private let makeSession: () -> URLSession
    private var session: URLSession?

    init(makeSession: @escaping () -> URLSession) {
        self.makeSession = makeSession
    }

    func send(_ request: URLRequest) {
        let activeSession = session ?? makeSession()
        session = activeSession
        activeSession.dataTask(with: request) { _, _, _ in }.resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
        session = nil
    }
}
