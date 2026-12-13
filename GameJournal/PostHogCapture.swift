import Foundation

enum PostHogCapture {
    // Public, ingestion-only project token. The diagnostics fixture rejects it.
    static let productionProjectToken = "phc_wJXNaQwUcPyxjb3ij7k8oZ5YaDcE8JkuJr6wVsYroxbE"

    static func request(for payload: some Encodable) -> URLRequest? {
        guard let body = try? JSONEncoder().encode(payload) else { return nil }

        var request = URLRequest(url: URL(string: "https://us.i.posthog.com/i/v0/e/")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("TabletopLedger", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        request.httpBody = body
        return request
    }

    static func ephemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration, delegate: PostHogRedirectPolicy(), delegateQueue: nil)
    }
}

private final class PostHogRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
