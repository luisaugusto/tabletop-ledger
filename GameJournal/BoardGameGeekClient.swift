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

    func search(_ query: String) async throws -> [BoardGameGeekMatch] {
        let request = try searchRequest(for: query)
        let (data, response) = try await Self.session.data(for: request, delegate: RejectRedirects())
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(SearchResponse.self, from: data).results
    }
}
