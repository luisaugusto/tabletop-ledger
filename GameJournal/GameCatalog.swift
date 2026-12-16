import Foundation
import Observation

/// Each editor owns its pending query. Editors share the catalog's cache and rate limit.
@MainActor @Observable
final class GameTitleSearch {
    enum Selection { case recent, catalog }

    private(set) var matches: [GameTitleSuggestion] = []
    @ObservationIgnored private var cached = false
    @ObservationIgnored private var query: String?
    @ObservationIgnored private var entry: GameNameEntry?
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    private let sleep: (Duration) async throws -> Void

    init(sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func update(_ text: String, catalog: BGDBClient?) {
        let normalized = BGDBClient.query(from: text)
        // Whitespace around the same query doesn't invalidate its visible results.
        if pending != nil, query == normalized, catalog != nil { return }
        cancel()
        query = normalized
        entry = .manual(.notSearched)
        guard let catalog, let query else { return }
        entry = .manual(.pending)
        pending = Task { [weak self, sleep] in
            do { try await sleep(.milliseconds(300)) }
            catch { return }
            guard !Task.isCancelled else { return }
            let results = await catalog.suggestions(for: query)
            // Even a transport that ignores cancellation cannot replace a newer result.
            guard !Task.isCancelled, let self else { return }
            switch results {
            case let .games(games, cached):
                self.cached = cached
                self.matches = games
                if games.isEmpty { self.entry = .manual(.noResults, cached: cached) }
            case .unavailable:
                self.entry = .manual(.unavailable)
            case .rateLimited:
                self.entry = .manual(.rateLimited)
            case .cancelled:
                break // No settled response for this query.
            }
        }
    }

    func didShowMatches() {
        guard !matches.isEmpty else { return }
        entry = .manual(.resultsShown, cached: cached)
    }

    func select(_ suggestion: GameTitleSuggestion, from list: Selection, in session: inout GameSession) {
        entry = list == .recent ? .recent : .catalogSearch(cached: cached)
        query = BGDBClient.query(from: suggestion.name)
        session.selectGame(suggestion)
        cancel()
    }

    // An untouched draft inherits the editor's creation source. Never forward the query.
    func gameNameEntry(for title: String) -> GameNameEntry? {
        guard let entry else { return nil }
        return query == BGDBClient.query(from: title) ? entry : .manual(.notSearched)
    }

    // Blur and Done dismiss the choices, but the save still needs the final outcome.
    func cancel() {
        pending?.cancel()
        pending = nil
        matches = []
    }
}

@MainActor
final class BGDBClient {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    private let send: Transport
    private let now: () -> Date
    private let report: (CatalogFailure) -> Void
    private var retryAt = Date.distantPast
    private var cache: [String: (expires: Date, matches: [GameTitleSuggestion])] = [:]

    init(now: @escaping () -> Date = Date.init, report: @escaping (CatalogFailure) -> Void,
         send: @escaping Transport) {
        self.now = now
        self.report = report
        self.send = send
    }

    static func live(consent: AnalyticsConsent?) -> BGDBClient {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        return BGDBClient(report: { consent?.captureCatalogFailure($0) }) { request in
            try await session.data(for: request)
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func query(from text: String) -> String? {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.count >= 2 ? query : nil
    }

    enum Suggestions: Equatable {
        case games([GameTitleSuggestion], cached: Bool = false)
        case rateLimited, unavailable, cancelled
    }

    func suggestions(for text: String) async -> Suggestions {
        guard let query = Self.query(from: text), !Task.isCancelled else { return .cancelled }
        let start = now()
        cache = cache.filter { $0.value.expires > start }
        if let cached = cache[query] { return .games(cached.matches, cached: true) }
        guard start >= retryAt else { return .rateLimited }

        var components = URLComponents(string: "https://api.theboardgamedb.com/v1/suggest")!
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "10")]
        // A literal plus is otherwise interpreted as a space by form-style decoders.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return .unavailable }
        do {
            let (data, response) = try await send(URLRequest(url: url))
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            let status = http.statusCode
            let received = now()
            if status == 429 {
                let alreadyLimited = received < retryAt
                let retry = http.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces)
                let seconds = retry.flatMap(Int.init).flatMap { $0 >= 0 ? TimeInterval($0) : nil }
                let deadline = seconds.map { received.addingTimeInterval($0) }
                    ?? retry.flatMap(Self.httpDate) ?? received.addingTimeInterval(60)
                retryAt = max(retryAt, deadline)
                if !alreadyLimited && !Task.isCancelled { report(.init(.rateLimited, status: status)) }
                return .rateLimited
            }
            guard !Task.isCancelled else { return .cancelled }
            guard (200...299).contains(status) else {
                report(.init(.http, status: status))
                return .unavailable
            }
            guard status != 204 else { return .games([]) }
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
                report(.init(.decoding, status: status))
                return .unavailable
            }
            var seen = Set<GameTitleSuggestion.ID>()
            let matches = Array(envelope.data.compactMap(\.game).filter { seen.insert($0.id).inserted }.prefix(5))
            if let expires = Self.expiration(http, received: received), expires > received {
                if cache.count >= 32, let oldest = cache.min(by: { $0.value.expires < $1.value.expires }) {
                    cache.removeValue(forKey: oldest.key)
                }
                cache[query] = (expires, matches)
            }
            return .games(matches)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else {
                return .cancelled
            }
            report(.init(.transport))
            return .unavailable
        }
    }

    private static func httpDate(_ text: String) -> Date? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return parser.date(from: text)
    }

    // Only retain explicitly fresh results in memory, including empty result sets.
    private static func expiration(_ response: HTTPURLResponse, received: Date) -> Date? {
        let directives = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased()
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        guard !directives.contains(where: { $0.hasPrefix("no-store") || $0.hasPrefix("no-cache") }),
              response.value(forHTTPHeaderField: "Vary") != "*" else { return nil }
        let date = response.value(forHTTPHeaderField: "Date").flatMap(httpDate) ?? received
        let age = response.value(forHTTPHeaderField: "Age").flatMap(TimeInterval.init) ?? 0
        let lifetime: TimeInterval
        if let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }) {
            guard let seconds = Int(maxAge.dropFirst("max-age=".count)) else { return nil }
            lifetime = TimeInterval(seconds)
        } else if let expires = response.value(forHTTPHeaderField: "Expires").flatMap(httpDate) {
            lifetime = expires.timeIntervalSince(date)
        } else {
            return nil
        }
        return received.addingTimeInterval(lifetime - max(0, age, received.timeIntervalSince(date)))
    }

    private struct Envelope: Decodable {
        let data: [Item]
    }

    private struct Item: Decodable {
        let game: GameTitleSuggestion?
        private enum CodingKeys: CodingKey { case kind, id, name, yearPublished }

        init(from decoder: Decoder) throws {
            let row = try decoder.container(keyedBy: CodingKeys.self)
            guard try row.decode(String.self, forKey: .kind) == "game" else {
                game = nil
                return
            }
            let id: String
            if let value = try? row.decode(Int64.self, forKey: .id) {
                id = String(value)
            } else {
                id = try row.decode(String.self, forKey: .id).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let name = try row.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !name.isEmpty else {
                throw DecodingError.dataCorruptedError(forKey: .name, in: row, debugDescription: "Missing game identity")
            }
            let year: Int?
            if let text = try? row.decode(String.self, forKey: .yearPublished) {
                year = Int(text)
            } else {
                year = try row.decodeIfPresent(Int.self, forKey: .yearPublished)
            }
            game = GameTitleSuggestion(name: name, bgdb: BGDBReference(id: id, yearPublished: year))
        }
    }
}
