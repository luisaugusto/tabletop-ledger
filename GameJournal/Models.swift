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

    fileprivate static func gameTitleKey(_ title: String) -> String {
        cleanedGameTitle(title)
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    fileprivate static func cleanedGameTitle(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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

struct MeProfileStats {
    static let weekCount = 12

    struct Week: Identifiable {
        let start: Date
        let count: Int
        var id: Date { start }
    }

    struct Highlight {
        let names: [String]
        let count: Int

        init(leadersOf candidates: [(name: String, count: Int)]) {
            let maximum = candidates.map(\.count).max() ?? 0
            names = candidates.filter { $0.count == maximum }.map(\.name).sorted { lhs, rhs in
                let order = lhs.localizedStandardCompare(rhs)
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            }
            count = maximum
        }
    }

    let weeks: [Week]
    let mostPlayedGame: Highlight
    let mostPlayedWith: Highlight

    init(journal: JournalData, playerID: UUID, calendar: Calendar, today: Date) {
        let played = journal.sessionsNewestFirst().filter { session in
            session.entries.contains { $0.playerID == playerID }
        }
        weeks = Self.weeklyActivity(played, calendar: calendar, today: today)

        let titles = Dictionary(grouping: played) { JournalData.gameTitleKey($0.game) }
        mostPlayedGame = Highlight(leadersOf: titles.compactMap { key, sessions in
            guard !key.isEmpty, let newest = sessions.first else { return nil }
            return (JournalData.cleanedGameTitle(newest.game), sessions.count)
        })

        var companionCounts: [UUID: Int] = [:]
        for session in played {
            for id in Set(session.entries.map(\.playerID)) where id != playerID {
                companionCounts[id, default: 0] += 1
            }
        }
        let names = Dictionary(journal.players.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        mostPlayedWith = Highlight(leadersOf: companionCounts.compactMap { id, count in
            names[id].map { ($0, count) }
        })
    }

    private static func weeklyActivity(_ sessions: [GameSession], calendar: Calendar, today: Date) -> [Week] {
        guard let current = calendar.dateInterval(of: .weekOfYear, for: today)?.start,
              let tomorrow = calendar.dateInterval(of: .day, for: today)?.end else { return [] }

        let starts = (0..<weekCount).reversed().compactMap { offset in
            // Recover the calendar boundary even when a week starts on a daylight saving transition.
            calendar.date(byAdding: .weekOfYear, value: -offset, to: current)
                .flatMap { calendar.dateInterval(of: .weekOfYear, for: $0)?.start }
        }
        guard let earliest = starts.first else { return [] }

        var counts: [Date: Int] = [:]
        for session in sessions where session.date >= earliest && session.date < tomorrow {
            if let start = calendar.dateInterval(of: .weekOfYear, for: session.date)?.start {
                counts[start, default: 0] += 1
            }
        }
        return starts.map { Week(start: $0, count: counts[$0, default: 0]) }
    }
}

enum SessionHistoryCount {
    static func accessibilityLabel(for count: Int) -> String {
        count == 1 ? String(localized: "\(count) logged session") : String(localized: "\(count) logged sessions")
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
