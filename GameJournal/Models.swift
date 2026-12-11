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
