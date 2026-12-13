import Foundation

enum SessionCreationSource: String, Encodable {
    case manual
    case playAgain = "play_again"
}

enum ProductEvent: Equatable {
    case sessionCreated(source: SessionCreationSource)
    case playAgainUsed
}

struct ProductAnalytics {
    let capture: (ProductEvent) -> Void
    static let disabled = ProductAnalytics { _ in }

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
            guard let request = PostHogCapture.request(for: payload) else { return }
            send(request)
        }
    }

    #if !DEBUG && !targetEnvironment(simulator)
    static func forProductionApp(bundleID: String?) -> Self {
        guard bundleID == productionBundleID else { return .disabled }
        return postHogProject(projectToken: PostHogCapture.productionProjectToken).gated {
            UserDefaults.standard.bool(forKey: preferenceKey)
        }
    }
    #endif

    static func postHogProject(projectToken: String) -> Self {
        let session = PostHogCapture.ephemeralSession()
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

        enum CodingKeys: String, CodingKey {
            case distinctID = "distinct_id"
            case processPersonProfile = "$process_person_profile"
            case geoIPDisabled = "$geoip_disable"
            case source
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
        case .sessionCreated(let source):
            self.event = "session_created"
            properties = Properties(source: source)
        case .playAgainUsed:
            self.event = "play_again_used"
            properties = Properties(source: nil)
        }
    }
}
#endif
