import DeviceCheck
import FirebaseAppCheck
import FirebaseCore
import Foundation

/// Initialized only for an eligible search in a build that explicitly selects the backend.
@MainActor
enum CatalogAppCheck {
    private static var eligibleBuild: Bool {
        #if LEDGER_ATTESTED_CATALOG && !DEBUG && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        return Bundle.main.bundleIdentifier == ProductAnalytics.productionBundleID
        #else
        return false
        #endif
    }

    private static let client: AppCheck? = {
        // Never inherit a default, debug or DeviceCheck provider from another configuration.
        guard eligibleBuild, DCAppAttestService.shared.isSupported,
              FirebaseApp.allApps?.isEmpty != false,
              let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path),
              options.bundleID == ProductAnalytics.productionBundleID,
              options.googleAppID.wholeMatch(of: #/1:[0-9]+:ios:[0-9a-fA-F]+/#) != nil,
              options.projectID?.isEmpty == false, options.apiKey?.isEmpty == false else { return nil }

        AppCheck.setAppCheckProviderFactory(AppAttestProviderFactory())
        FirebaseApp.configure(options: options)
        guard let app = FirebaseApp.app() else { return nil }
        return AppCheck.appCheck(app: app)
    }()

    static func token(forcingRefresh: Bool) async throws -> String {
        guard let client else { throw URLError(.userAuthenticationRequired) }
        // Let the SDK reuse only current tokens. Force a refresh after a backend rejection.
        let proof = try await client.token(forcingRefresh: forcingRefresh)
        guard proof.expirationDate > Date() else { throw URLError(.userAuthenticationRequired) }
        return proof.token
    }
}
