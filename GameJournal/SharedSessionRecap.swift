import Foundation

/// The entire application payload of a shared root. It has no journal or player identifiers.
struct SharedSessionRecap: Codable, Equatable {
    struct PlayerScore: Codable, Equatable {
        let displayName: String
        let score: String?
        let isWinner: Bool
    }

    let game: String
    let day: Date
    let players: [PlayerScore]

    var winnerCount: Int { players.filter(\.isWinner).count }
    var dateLabel: String {
        var format = Date.FormatStyle.dateTime.month(.wide).day().year()
        format.timeZone = .gmt
        return day.formatted(format)
    }

    init(session: GameSession, playerName: (UUID) -> String, timeZone: TimeZone = .current, keepingDay: Date? = nil) {
        game = session.game
        // Store a calendar day at midnight UTC so recipients in other time zones see the same date.
        var localCalendar = Calendar(identifier: .gregorian)
        localCalendar.timeZone = timeZone
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = .gmt
        let components = localCalendar.dateComponents([.year, .month, .day], from: session.date)
        day = keepingDay ?? utcCalendar.date(from: components) ?? utcCalendar.startOfDay(for: session.date)
        players = session.entries.map { entry in
            PlayerScore(displayName: playerName(entry.playerID), score: session.finalScore(for: entry), isWinner: entry.isWinner)
        }
    }
}

/// Stores only account-and-share keys supplied by the sharing service.
struct SharedSessionRemovals {
    private let url: URL
    private var keys: Set<String>

    init(url: URL) {
        self.url = url
        keys = (try? JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))) ?? []
    }

    func contains(_ key: String) -> Bool { keys.contains(key) }

    mutating func removeFromView(_ key: String) throws {
        var next = keys
        next.insert(key)
        try persist(next)
    }

    mutating func restoreToView(_ key: String) throws {
        var next = keys
        guard next.remove(key) != nil else { return }
        try persist(next)
    }

    private mutating func persist(_ next: Set<String>) throws {
        try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        keys = next
    }
}
