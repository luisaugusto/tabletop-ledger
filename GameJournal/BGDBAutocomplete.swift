import Foundation

struct BGDBAutocompleteFailure: Error, Hashable {
    enum Category: String {
        case rateLimited = "rate_limited"
        case transport
        case http
        case decoding
    }

    let category: Category
    var httpStatus: Int? = nil

    var properties: [String: Any] {
        var properties: [String: Any] = [
            "provider": "bgdb",
            "endpoint": "suggest_games",
            "error_category": category.rawValue
        ]
        if let httpStatus, (100...599).contains(httpStatus) {
            properties["http_status"] = httpStatus
        }
        return properties
    }

    static func approvedProperties(from properties: [String: Any]) -> [String: Any] {
        guard properties["provider"] as? String == "bgdb",
              properties["endpoint"] as? String == "suggest_games",
              let category = (properties["error_category"] as? String).flatMap(Category.init(rawValue:)) else {
            return [:]
        }
        return Self(category: category, httpStatus: properties["http_status"] as? Int).properties
    }
}

#if os(macOS) || (DEBUG && targetEnvironment(simulator))
import Observation

@MainActor @Observable
final class BGDBAutocomplete {
    typealias Load = @MainActor (URLRequest) async throws -> (Data, URLResponse)

    enum State: Equatable {
        case idle
        case loading
        case results([String], elapsed: Duration?) // nil for an in-memory cache hit
        case failed(BGDBAutocompleteFailure.Category, elapsed: Duration, retryAt: Date?)
        case coolingDown(until: Date)
    }

    private struct CachedNames {
        let names: [String]
        let expires: Date
    }

    private(set) var title = ""
    private(set) var state: State = .idle

    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var cache: [String: CachedNames] = [:]
    @ObservationIgnored private var retryAt: Date?
    @ObservationIgnored private var reportedUntil: [BGDBAutocompleteFailure: Date] = [:]
    private let load: Load
    private let analytics: ProductAnalytics
    private let now: () -> Date
    private let wait: (Duration) async throws -> Void

    init(load: @escaping Load, analytics: ProductAnalytics = .disabled, now: @escaping () -> Date = Date.init,
         wait: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.load = load
        self.analytics = analytics
        self.now = now
        self.wait = wait
    }

    @discardableResult
    func updateTitle(_ title: String) -> Task<Void, Never>? {
        cancel()
        self.title = title
        let query = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 3 else { return nil }

        let currentTime = now()
        cache = cache.filter { $0.value.expires > currentTime }
        if let hit = cache[query] {
            state = .results(hit.names, elapsed: nil)
            return nil
        }
        if let retryAt, currentTime < retryAt {
            state = .coolingDown(until: retryAt)
            return nil
        }

        state = .loading
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try await wait(.milliseconds(350))
                try Task.checkCancellation()
                await fetch(query)
            } catch {
                if !Task.isCancelled { state = .idle }
            }
        }
        pending = task
        return task
    }

    @discardableResult
    func useTitle(_ suggestion: String? = nil) -> String {
        cancel()
        if let suggestion { title = suggestion }
        return title
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        state = .idle
    }

    private func fetch(_ query: String) async {
        let start = ContinuousClock.now
        do {
            let (data, response) = try await load(Self.request(for: query))
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                recordFailure(.init(category: .transport), since: start)
                return
            }

            switch http.statusCode {
            case 429:
                retryAt = Self.retryDate(http.value(forHTTPHeaderField: "Retry-After"), from: now())
                recordFailure(.init(category: .rateLimited, httpStatus: 429), since: start, retryAt: retryAt)
            case 200..<300:
                do {
                    let names = http.statusCode == 204 ? [] : try JSONDecoder().decode(Suggestions.self, from: data).names
                    cache(names, for: query, response: http)
                    state = .results(names, elapsed: start.duration(to: .now))
                } catch {
                    recordFailure(.init(category: .decoding, httpStatus: http.statusCode), since: start)
                }
            default:
                recordFailure(.init(category: .http, httpStatus: http.statusCode), since: start)
            }
        } catch is CancellationError {
            if !Task.isCancelled { state = .idle }
        } catch let error as URLError where error.code == .cancelled {
            if !Task.isCancelled { state = .idle }
        } catch {
            if !Task.isCancelled {
                recordFailure(.init(category: .transport), since: start)
            }
        }
    }

    private func recordFailure(_ failure: BGDBAutocompleteFailure, since start: ContinuousClock.Instant,
                               retryAt: Date? = nil) {
        state = .failed(failure.category, elapsed: start.duration(to: .now), retryAt: retryAt)
        let currentTime = now()
        reportedUntil = reportedUntil.filter { $0.value > currentTime }
        if reportedUntil[failure] == nil, analytics.captureBGDBAutocompleteFailure(failure) {
            reportedUntil[failure] = retryAt ?? currentTime.addingTimeInterval(60)
        }
    }

    private static func request(for query: String) -> URLRequest {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.theboardgamedb.com"
        url.path = "/v1/suggest"
        url.queryItems = [URLQueryItem(name: "q", value: query)]
        // Preserve literal plus signs when the server decodes the query as form data.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func cache(_ names: [String], for query: String, response: HTTPURLResponse) {
        guard let header = response.value(forHTTPHeaderField: "Cache-Control") else { return }
        let directives = header.lowercased().split(separator: ",").map { directive in
            directive.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let keys = directives.compactMap(\.first)
        guard !keys.contains("no-store"), !keys.contains("no-cache"),
              let maxAge = directives.first(where: { $0.first == "max-age" && $0.count == 2 })?.last,
              let seconds = Int(maxAge.trimmingCharacters(in: CharacterSet(charactersIn: "\""))), seconds > 0 else {
            return
        }
        let age = max(0, Int(response.value(forHTTPHeaderField: "Age") ?? "") ?? 0)
        let lifetime = min(60, seconds - age)
        guard lifetime > 0 else { return }
        if cache.count >= 32, let oldest = cache.min(by: { $0.value.expires < $1.value.expires })?.key {
            cache.removeValue(forKey: oldest)
        }
        cache[query] = CachedNames(names: names, expires: now().addingTimeInterval(TimeInterval(lifetime)))
    }

    private static func retryDate(_ header: String?, from now: Date) -> Date {
        if let value = header?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let seconds = Int(value), seconds >= 0 {
                return now.addingTimeInterval(TimeInterval(seconds))
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: value) { return max(date, now) }
        }
        return now.addingTimeInterval(60)
    }

    private struct Suggestions: Decodable {
        private enum Keys: String, CodingKey { case suggestions, results, data }
        let names: [String]

        init(from decoder: Decoder) throws {
            let rows: [Suggestion]
            if let envelope = try? decoder.container(keyedBy: Keys.self) {
                rows = try envelope.decodeIfPresent([Suggestion].self, forKey: .suggestions)
                    ?? envelope.decodeIfPresent([Suggestion].self, forKey: .results)
                    ?? envelope.decode([Suggestion].self, forKey: .data)
            } else {
                rows = try decoder.singleValueContainer().decode([Suggestion].self)
            }
            names = rows.prefix(5).map(\.name)
        }
    }

    private struct Suggestion: Decodable {
        private enum Keys: String, CodingKey { case name, title }
        let name: String

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                name = text
            } else {
                let fields = try decoder.container(keyedBy: Keys.self)
                name = try fields.decodeIfPresent(String.self, forKey: .name) ?? fields.decode(String.self, forKey: .title)
            }
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Blank game name"))
            }
        }
    }
}
#endif
