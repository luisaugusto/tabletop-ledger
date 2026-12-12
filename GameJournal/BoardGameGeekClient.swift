import Foundation

struct BoardGameGeekMatch: Decodable, Identifiable, Sendable {
    let id: Int
    let title: String
    let year: Int?
}

struct BoardGameGeekClient: Sendable {
    private struct Query: Encodable {
        let query: String
    }

    private struct SearchResponse: Decodable {
        let results: [BoardGameGeekMatch]
    }

    private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 8
        return URLSession(configuration: configuration)
    }()

    private let endpoint: URL

    init?(endpoint: String) {
        guard let components = URLComponents(string: endpoint),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil, let url = components.url else { return nil }
        self.endpoint = url
    }

    func searchRequest(for query: String) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Query(query: query))
        return request
    }

    func search(
        _ query: String,
        send: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
            try await BoardGameGeekClient.session.data(for: request, delegate: RejectRedirects())
        }
    ) async throws -> [BoardGameGeekMatch] {
        let request = try searchRequest(for: query)
        while true {
            try Task.checkCancellation()
            let (data, response) = try await send(request)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            if response.statusCode == 200 {
                return try JSONDecoder().decode(SearchResponse.self, from: data).results
            }
            // The proxy sends a positive delay in whole seconds.
            guard response.statusCode == 429,
                  let retryAfter = response.value(forHTTPHeaderField: "Retry-After"),
                  let seconds = Int(retryAfter.trimmingCharacters(in: .whitespaces)),
                  seconds > 0 else {
                throw URLError(.badServerResponse)
            }
            try await Task.sleep(for: .seconds(seconds))
        }
    }
}
