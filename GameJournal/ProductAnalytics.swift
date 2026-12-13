import Foundation

enum SessionCreationSource: String, Encodable {
    case manual
    case playAgain = "play_again"
}

enum ProductEvent: Equatable {
    case sessionCreated(source: SessionCreationSource, scoreMode: ScoreFormat)
    case playAgainUsed
}

struct ProductAnalytics {
    let consent: AnalyticsConsent?
    let capture: @MainActor (ProductEvent) -> Void
    static let disabled = ProductAnalytics { _ in }

    init(_ capture: @escaping @MainActor (ProductEvent) -> Void) {
        consent = nil
        self.capture = capture
    }

    @MainActor init(consent: AnalyticsConsent) {
        self.consent = consent
        capture = consent.capture
    }

    @MainActor func captureWriteFailure(_ operation: JournalWriteOperation) {
        consent?.captureWriteFailure(operation)
    }

    func gated(by isEnabled: @escaping () -> Bool) -> Self {
        ProductAnalytics { event in
            if isEnabled() { capture(event) }
        }
    }

    // Only the production bundle offers the opt-in. Simulator and preview
    // builds must use a separately configured synthetic test journal.
    static let productionBundleID = "app.luis.GameJournal"
    static let preferenceKey = "shareOptionalProductAnalytics"
}

#if os(iOS)
extension ProductAnalytics {
    static func postHog(projectToken: String, send: @escaping (URLRequest) -> Void) -> Self {
        ProductAnalytics { event in
            let payload = PostHogEvent(projectToken: projectToken, event: event)
            guard let body = try? JSONEncoder().encode(payload) else { return }

            var request = URLRequest(url: URL(string: "https://us.i.posthog.com/i/v0/e/")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("TabletopLedger", forHTTPHeaderField: "User-Agent")
            request.setValue("*", forHTTPHeaderField: "Accept-Language")
            request.httpBody = body
            send(request)
        }
    }

    #if !DEBUG && !targetEnvironment(simulator)
    static func forProductionApp(bundleID: String?) -> Self {
        guard bundleID == productionBundleID else { return .disabled }
        // This is PostHog's public, ingestion-only project token, not a personal API key.
        return postHogProject(projectToken: "phc_wJXNaQwUcPyxjb3ij7k8oZ5YaDcE8JkuJr6wVsYroxbE").gated {
            UserDefaults.standard.bool(forKey: preferenceKey)
        }
    }
    #endif

    static func postHogProject(projectToken: String) -> Self {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration, delegate: PostHogRedirectPolicy(), delegateQueue: nil)
        return postHog(projectToken: projectToken) { request in
            session.dataTask(with: request) { _, _, _ in }.resume()
        }
    }
}

private struct PostHogEvent: Encodable {
    struct Properties: Encodable {
        let distinctID = UUID().uuidString
        let processPersonProfile = false
        let geoIPDisabled = true
        let source: SessionCreationSource?
        let scoreMode: ScoreFormat?

        enum CodingKeys: String, CodingKey {
            case distinctID = "distinct_id"
            case processPersonProfile = "$process_person_profile"
            case geoIPDisabled = "$geoip_disable"
            case source
            case scoreMode = "score_mode"
        }
    }

    let apiKey: String
    let event: String
    let properties: Properties

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key"
        case event
        case properties
    }

    init(projectToken: String, event: ProductEvent) {
        apiKey = projectToken
        switch event {
        case .sessionCreated(let source, let scoreMode):
            self.event = "session_created"
            properties = Properties(source: source, scoreMode: scoreMode)
        case .playAgainUsed:
            self.event = "play_again_used"
            properties = Properties(source: nil, scoreMode: nil)
        }
    }
}

private final class PostHogRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
#endif
