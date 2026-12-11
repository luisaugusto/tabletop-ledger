import Foundation

struct Player: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var isMe = false
}
struct Entry: Identifiable, Codable, Hashable {
    var id = UUID()
    var playerID: UUID
    var score: String = ""
    var isWinner = false
}
struct GameSession: Identifiable, Codable, Hashable {
    var id = UUID()
    var game: String = ""
    var date = Date()
    var entries: [Entry] = []
    var rating = 0
    var notes = ""
    var photo: Data? = nil

    static func recentTitles(in sessions: [GameSession], matching query: String) -> [String] {
        let foldedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil)
        var seen: Set<String> = []
        var titles: [String] = []
        // Stable sorting keeps the saved order when sessions share a date.
        for session in sessions.sorted(by: { $0.date > $1.date }) {
            let title = session.game.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: .caseInsensitive, locale: nil)
            guard !title.isEmpty, foldedQuery.isEmpty || title.contains(foldedQuery),
                  seen.insert(title).inserted else { continue }
            titles.append(session.game)
            if titles.count == 3 { break }
        }
        return titles
    }

    func playAgainDraft() -> GameSession {
        GameSession(game: game, entries: entries.map { Entry(playerID: $0.playerID) })
    }
}
enum SessionFilter {
    case gameTitle(String)
}
struct JournalData: Codable {
    var players: [Player] = [Player(name: "Me", isMe: true)]
    var sessions: [GameSession] = []

    func sessionsNewestFirst(matching filter: SessionFilter? = nil) -> [GameSession] {
        let matches: [GameSession]
        switch filter {
        case .gameTitle(let title):
            let key = Self.gameTitleKey(title)
            matches = sessions.filter { Self.gameTitleKey($0.game) == key }
        case nil:
            matches = sessions
        }
        return matches.sorted { $0.date > $1.date }
    }

    private static func gameTitleKey(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}
struct PlayerStats {
    var played: Int
    var wins: Int
    var decided: Int
    var rate: String { decided == 0 ? "—" : "\(Int((Double(wins) / Double(decided) * 100).rounded()))%" }
    static func calculate(_ playerID: UUID, sessions: [GameSession]) -> PlayerStats {
        let played = sessions.filter { $0.entries.contains { $0.playerID == playerID } }
        let decided = played.filter { $0.entries.contains(where: \.isWinner) }
        let wins = decided.filter { $0.entries.contains { $0.playerID == playerID && $0.isWinner } }
        return .init(played: played.count, wins: wins.count, decided: decided.count)
    }

    static func companionCount(_ playerID: UUID, sessions: [GameSession]) -> Int {
        let played = sessions.filter { $0.entries.contains { $0.playerID == playerID } }
        return Set(played.flatMap { $0.entries.map(\.playerID) }).subtracting([playerID]).count
    }
}

struct HistorySummary {
    let start: Date
    let today: Date
    let stats: PlayerStats
    let companionCount: Int

    init(playerID: UUID, sessions: [GameSession], now: Date, calendar: Calendar) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -29, to: today) ?? today)
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: today) ?? today)
        let window = sessions.filter { $0.date >= start && $0.date < tomorrow }

        self.start = start
        self.today = today
        stats = PlayerStats.calculate(playerID, sessions: window)
        companionCount = PlayerStats.companionCount(playerID, sessions: window)
    }
}

struct GameTitleGroup: Identifiable {
    let id: String
    let title: String
    let sessions: [GameSession]
    let stats: PlayerStats

    static func all(in sessions: [GameSession], playerID: UUID) -> [Self] {
        Dictionary(grouping: sessions) { key(for: $0.game) }
            .compactMap { Self(id: $0.key, sessions: $0.value, playerID: playerID) }
            .sorted { lhs, rhs in
                let order = lhs.title.localizedStandardCompare(rhs.title)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
    }

    static func find(_ id: String, in sessions: [GameSession], playerID: UUID) -> Self? {
        Self(id: id, sessions: sessions.filter { key(for: $0.game) == id }, playerID: playerID)
    }

    private init?(id: String, sessions: [GameSession], playerID: UUID) {
        guard !id.isEmpty else { return nil }
        let newestFirst = sessions.sorted { lhs, rhs in
            if lhs.date == rhs.date { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.date > rhs.date
        }
        guard let newest = newestFirst.first else { return nil }
        self.id = id
        title = Self.cleaned(newest.game)
        self.sessions = newestFirst
        stats = PlayerStats.calculate(playerID, sessions: sessions)
    }

    private static func cleaned(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func key(for title: String) -> String {
        cleaned(title).folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
}

enum SessionHistoryCount {
    static func accessibilityLabel(for totalCount: Int?) -> String? {
        totalCount.map { count in
            count == 1 ? String(localized: "\(count) logged session") : String(localized: "\(count) logged sessions")
        }
    }
}

struct SessionRecapContent {
    struct Row: Identifiable {
        let id: UUID
        let name: String
        let score: String
        let isWinner: Bool

        var hasScore: Bool { !score.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    let game: String
    let rows: [Row]
    let winnerCount: Int

    var winnerLabel: String { winnerCount > 1 ? "Co-winner" : "Winner" }

    init(session: GameSession, playerName: (UUID) -> String) {
        game = session.game
        rows = session.entries.map { entry in
            Row(id: entry.id, name: playerName(entry.playerID), score: entry.score, isWinner: entry.isWinner)
        }
        winnerCount = rows.filter(\.isWinner).count
    }

    func accessibilitySummary(includesPhoto: Bool) -> String {
        var parts = [game]
        for row in rows {
            parts.append(row.name)
            parts.append(row.hasScore ? row.score : "No score")
            if row.isWinner { parts.append(winnerLabel) }
        }
        if winnerCount == 0 { parts.append("No winner recorded") }
        parts.append(includesPhoto ? "Session photo included" : "Session photo excluded")
        return parts.joined(separator: ". ")
    }
}
