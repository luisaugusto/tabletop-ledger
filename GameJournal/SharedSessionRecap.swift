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
    // Random, share-specific child keys in gallery order. Absent on legacy and private galleries.
    var photoIDs: [UUID]?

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

/// List-only projection. A received recap never acquires a journal or player identity.
enum SessionListItem: Identifiable {
    case logged(GameSession)
    case shared(id: String, recap: SharedSessionRecap, date: Date)

    var id: String {
        switch self {
        case .logged(let session): session.id.uuidString
        case .shared(let id, _, _): "shared-\(id)"
        }
    }

    var game: String {
        switch self {
        case .logged(let session): session.game
        case .shared(_, let recap, _): recap.game
        }
    }

    var date: Date {
        switch self {
        case .logged(let session): session.date
        case .shared(_, _, let date): date
        }
    }

    var playerCount: Int {
        switch self {
        case .logged(let session): session.entries.count
        case .shared(_, let recap, _): recap.players.count
        }
    }

    var loggedSession: GameSession? {
        if case .logged(let session) = self { return session }
        return nil
    }
}

extension SessionFilters {
    func listItems(in journal: JournalData, shared: [(id: String, recap: SharedSessionRecap)],
                   calendar: Calendar, now: Date = .now) -> [SessionListItem] {
        let logged = sessions(in: journal, calendar: calendar, now: now).map(SessionListItem.logged)
        // A display name in someone else's recap cannot establish identity or participation.
        guard !shared.isEmpty, outcome == nil, playerID == nil else { return logged }
        let key = gameTitle.map(JournalData.gameTitleKey)
        let dates = playDate?.dates(through: now, calendar: calendar)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        let received = shared.compactMap { id, recap -> SessionListItem? in
            if let key, key != JournalData.gameTitleKey(recap.game) { return nil }
            // Compare the owner's calendar day at midnight in the viewer's time zone.
            let day = utc.dateComponents([.year, .month, .day], from: recap.day)
            guard let date = local.date(from: day) else { return nil }
            if let dates, !dates.includesDay(of: date, calendar: calendar) { return nil }
            return .shared(id: id, recap: recap, date: date)
        }
        return (logged + received).sorted { $0.date > $1.date }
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
