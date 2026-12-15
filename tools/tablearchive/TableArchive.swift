import Foundation
import Observation

// Preserve the server's order, including duplicate names. Never infer an
// expansion from punctuation in the title (e.g. Ticket to Ride: Europe).
struct Suggestion: Codable, Equatable {
    let name: String
    let year: Int?
    let edition: String?
    let type: String?
    let isExpansion: Bool?

    enum Field: String, CodingKey {
        case name, title, year, yearPublished, edition, type, itemType, isExpansion
    }

    init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            name = value
            year = nil
            edition = nil
            type = nil
            isExpansion = nil
        } else {
            let row = try decoder.container(keyedBy: Field.self)
            name = try row.decodeIfPresent(String.self, forKey: .name) ?? row.decode(String.self, forKey: .title)
            let yearKey: Field = row.contains(.year) ? .year : .yearPublished
            year = (try? row.decode(Int.self, forKey: yearKey))
                ?? (try? row.decode(String.self, forKey: yearKey)).flatMap(Int.init)
            edition = try? row.decode(String.self, forKey: .edition)
            type = try row.decodeIfPresent(String.self, forKey: .type)
                ?? row.decodeIfPresent(String.self, forKey: .itemType)
            isExpansion = try row.decodeIfPresent(Bool.self, forKey: .isExpansion)
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Missing name"))
        }
    }

    var expansion: Bool? {
        if let isExpansion { return isExpansion }
        switch type?.lowercased() {
        case "base", "base_game", "boardgame", "game": return false
        case "expansion", "boardgameexpansion": return true
        default: return nil
        }
    }

    static func decode(_ data: Data) throws -> [Self] {
        struct Envelope: Decodable {
            let suggestions, data, items, results: [Suggestion]?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if let rows = try? decoder.decode([Self].self, from: data) { return rows }
        let envelope = try decoder.decode(Envelope.self, from: data)
        guard let rows = envelope.suggestions ?? envelope.data ?? envelope.items ?? envelope.results else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Missing suggestions"))
        }
        return rows
    }
}

enum Failure: String {
    case rateLimited = "rate_limited"
    case transport, http, decoding
}

struct Reply {
    let response: HTTPURLResponse
    let body: Data

    func retryDate(now: Date) -> Date {
        let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces)
        if let value, let seconds = UInt(value) {
            return now.addingTimeInterval(TimeInterval(seconds))
        }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return value.flatMap(parser.date(from:)) ?? now.addingTimeInterval(60)
    }

    // Cache only responses with explicit freshness, in memory, for at most one minute.
    var freshness: TimeInterval {
        let directives = response.value(forHTTPHeaderField: "Cache-Control")?
            .lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        guard !directives.contains(where: { $0.hasPrefix("no-cache") || $0 == "no-store" }),
              response.value(forHTTPHeaderField: "Vary") != "*",
              let limit = directives.first(where: { $0.hasPrefix("max-age=") }),
              let seconds = UInt(limit.dropFirst("max-age=".count)) else { return 0 }
        let age = UInt(response.value(forHTTPHeaderField: "Age") ?? "0") ?? seconds
        return min(60, max(0, Double(seconds) - Double(age)))
    }
}

@MainActor @Observable final class Autocomplete {
    typealias Fetch = (URLRequest) async throws -> Reply

    enum State: Equatable {
        case idle, waiting, matches([Suggestion]), unavailable(Failure), cooldown

        var suggestions: [Suggestion] {
            if case .matches(let rows) = self { return rows }
            return []
        }
    }

    private(set) var text = ""
    private(set) var state = State.idle
    private(set) var milliseconds: Double?
    private(set) var status: Int?
    private let fetch: Fetch
    private let report: (Failure, Int?) -> Void
    private let now: () -> Date
    private let debounce: Duration
    @ObservationIgnored private var pending: Task<Void, Never>?
    private var cache: [String: (expires: Date, rows: [Suggestion])] = [:]
    private var resumeAt = Date.distantPast

    var retryAfterSeconds: TimeInterval? {
        guard status == 429 else { return nil }
        return max(0, resumeAt.timeIntervalSince(now())).rounded(.up)
    }

    init(debounce: Duration = .milliseconds(300), now: @escaping () -> Date = Date.init,
         report: @escaping (Failure, Int?) -> Void, fetch: @escaping Fetch) {
        self.debounce = debounce
        self.now = now
        self.report = report
        self.fetch = fetch
    }

    static func request(_ query: String) -> URLRequest {
        var url = URLComponents(string: "https://tablearchive.dev/v1/items/suggest")!
        url.queryItems = [URLQueryItem(name: "q", value: query)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: url.url!, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func select(_ value: String) {
        pending?.cancel()
        text = value
        state = .idle
        milliseconds = nil
        status = nil
    }

    @discardableResult
    func edit(_ input: String) -> Task<Void, Never>? {
        select(input)
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        cache = cache.filter { $0.value.expires > now() }
        if let cached = cache[query] {
            state = .matches(cached.rows)
            return nil
        }
        guard now() >= resumeAt else {
            state = .cooldown
            return nil
        }
        state = .waiting
        pending = Task {
            do { try await Task.sleep(for: debounce) } catch { return }
            guard !Task.isCancelled else { return }
            guard now() >= resumeAt else {
                state = .cooldown
                return
            }
            let request = Self.request(query)
            let start = ContinuousClock.now
            do {
                let reply = try await fetch(request)
                let code = reply.response.statusCode
                // A late 429 still tells us when the next request is permitted.
                if code == 429 { resumeAt = max(resumeAt, reply.retryDate(now: now())) }
                guard !Task.isCancelled else { return }
                milliseconds = Self.elapsed(since: start)
                status = code
                guard (200...299).contains(code) else {
                    fail(code == 429 ? .rateLimited : .http)
                    return
                }
                guard let rows = code == 204 ? [] : try? Suggestion.decode(reply.body) else {
                    fail(.decoding)
                    return
                }
                let freshness = reply.freshness
                if freshness > 0 {
                    cache[query] = (now().addingTimeInterval(freshness), rows)
                }
                state = .matches(rows)
            } catch {
                guard !Task.isCancelled else { return }
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    state = .idle
                    return
                }
                milliseconds = Self.elapsed(since: start)
                fail(.transport)
            }
        }
        return pending
    }

    private func fail(_ failure: Failure) {
        state = .unavailable(failure)
        report(failure, status)
    }

    private static func elapsed(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }
}
