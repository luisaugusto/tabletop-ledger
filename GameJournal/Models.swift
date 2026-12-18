import Foundation

struct Player: Identifiable, Codable, Hashable {
    static let defaultSelfName = "Me"

    var id = UUID()
    var name: String
    var isMe = false

    var usesDefaultSelfName: Bool { isMe && name == Self.defaultSelfName }

    func displayName(in roster: [Player]) -> String {
        let name = self.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = roster.filter {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }
        if matches.count > 1, let index = matches.firstIndex(where: { $0.id == id }) {
            return "\(name) (\(index + 1))"
        }
        return name
    }
}
struct Entry: Identifiable, Codable, Hashable {
    var id = UUID()
    var playerID: UUID
    var score: String = ""
    var isWinner = false
    var subtotals: [UUID: String] = [:]

    func subtotal(for categoryID: UUID) -> ScoreSubtotal {
        ScoreSubtotal(subtotals[categoryID, default: ""])
    }
}

enum ScoreFormat: String, Codable {
    case single
    case breakdown
}

struct ScoreCategory: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
}

struct SubtotalField: Hashable {
    let entryID: UUID
    let categoryID: UUID
}

enum ScoreSubtotal: Equatable {
    case blank
    case points(Int)
    case invalid

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self = .blank
        } else if let points = Int(trimmed.replacingOccurrences(of: "−", with: "-")) {
            self = .points(points)
        } else {
            self = .invalid
        }
    }
}

struct SessionPhoto: Identifiable, Codable, Hashable {
    static let limit = 8
    static let maxBytes = 1_048_576
    static let maxLegacyBytes = 8 * maxBytes

    var id = UUID()
    var position = 1
    let data: Data

    static func legacy(_ data: Data, sessionID: UUID) -> Self {
        // The session ID reserves one slot for the pre-gallery attachment on every device.
        Self(id: sessionID, position: 0, data: data)
    }

    func isValid(for sessionID: UUID) -> Bool {
        let isLegacy = id == sessionID
        guard !data.isEmpty, data.count <= (isLegacy ? Self.maxLegacyBytes : Self.maxBytes) else { return false }
        return isLegacy ? position == 0 : (1..<Int.max).contains(position)
    }

    static func precedes(_ first: Self, _ second: Self) -> Bool {
        if first.position != second.position { return first.position < second.position }
        // Offline devices can independently append to the same position.
        return first.id.uuidString < second.id.uuidString
    }

    static func validate(_ photos: [Self], for sessionID: UUID) throws {
        guard photos.count <= limit else { throw SessionPhotoError.limit }
        guard Set(photos.map(\.id)).count == photos.count,
              photos.allSatisfy({ $0.isValid(for: sessionID) }) else { throw SessionPhotoError.invalid }
    }
}

struct SessionPhotoPage {
    let number: Int
    let previousID: UUID?
    let nextID: UUID?

    var showsControls: Bool { previousID != nil || nextID != nil }

    init(photos: [SessionPhoto], selected: UUID) {
        let index = photos.firstIndex { $0.id == selected } ?? 0
        number = photos.isEmpty ? 0 : index + 1
        previousID = photos.indices.contains(index - 1) ? photos[index - 1].id : nil
        nextID = photos.indices.contains(index + 1) ? photos[index + 1].id : nil
    }
}

enum SessionPhotoError: LocalizedError {
    case limit, invalid

    var errorDescription: String? {
        switch self {
        case .limit: "A session can have up to \(SessionPhoto.limit) photos. Remove a photo to make room."
        case .invalid: "An attached photo couldn’t be saved."
        }
    }
}

struct BGDBReference: Codable, Hashable {
    let id: String
    let yearPublished: Int?
}

struct GameTitleSuggestion: Identifiable, Equatable {
    enum ID: Hashable {
        case recent(String)
        case bgdb(String)
    }

    let name: String
    let bgdb: BGDBReference?

    var id: ID {
        if let bgdb { return .bgdb(bgdb.id) }
        return .recent(name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil))
    }

    var label: String {
        guard let year = bgdb?.yearPublished else { return name }
        return "\(name) (\(year))"
    }
}

struct SessionExpansion: Identifiable, Codable, Hashable {
    enum ID: Hashable {
        case bgdb(String)
        case manual(String)
    }

    let bgdbID: String?
    let name: String

    var id: ID {
        if let bgdbID { return .bgdb(bgdbID) }
        return .manual(JournalData.gameTitleKey(name))
    }
}

/// The sheet edits a copy. Keep unchecked saved and manual choices available until Done.
struct ExpansionSelection {
    private(set) var selected: [SessionExpansion]
    private var local: [SessionExpansion]

    init(_ saved: [SessionExpansion]) {
        selected = saved
        local = saved
    }

    func choices(with catalog: [SessionExpansion]) -> [SessionExpansion] {
        var seen = Set<SessionExpansion.ID>()
        return (catalog + local).filter { seen.insert($0.id).inserted }
    }

    func contains(_ expansion: SessionExpansion) -> Bool {
        selected.contains { $0.id == expansion.id }
    }

    mutating func toggle(_ expansion: SessionExpansion) {
        if contains(expansion) {
            selected.removeAll { $0.id == expansion.id }
        } else {
            // A matching catalog option may have arrived after manual entry.
            // Only an explicit tap can replace that entry with a catalog ID.
            selected.removeAll {
                ($0.bgdbID == nil || expansion.bgdbID == nil) &&
                JournalData.gameTitleKey($0.name) == JournalData.gameTitleKey(expansion.name)
            }
            selected.append(expansion)
        }
    }

    func canAdd(_ name: String, catalog: [SessionExpansion]) -> Bool {
        let key = JournalData.gameTitleKey(name)
        return !key.isEmpty && !(local + catalog).contains { JournalData.gameTitleKey($0.name) == key }
    }

    mutating func add(_ name: String, catalog: [SessionExpansion]) {
        guard canAdd(name, catalog: catalog) else { return }
        let item = SessionExpansion(bgdbID: nil, name: JournalData.gameTitleLabel(name))
        local.append(item)
        selected.append(item)
    }
}

struct GameSession: Identifiable, Codable, Hashable {
    var id = UUID()
    var game: String = "" {
        didSet {
            // Saving trims the title. Don't discard choices just for that cleanup.
            let trim = CharacterSet.whitespacesAndNewlines
            if game.trimmingCharacters(in: trim) != oldValue.trimmingCharacters(in: trim) {
                bgdb = nil
                expansions = []
            }
        }
    }
    private(set) var bgdb: BGDBReference?
    var expansions: [SessionExpansion] = []
    var date = Date()
    var entries: [Entry] = []
    var rating = 0
    var notes = ""
    var photos: [SessionPhoto] = []
    var coverPhotoID: UUID?
    var scoreFormat: ScoreFormat = .single
    var scoreCategories: [ScoreCategory] = []

    var expansionNames: String { expansions.map(\.name).joined(separator: ", ") }

    // The private session record can arrive before its photo assets.
    // Resolve against this gallery without losing a pending selection.
    var coverPhoto: SessionPhoto? {
        photos.first { $0.id == coverPhotoID } ?? photos.first
    }

    var primaryPhoto: Data? { coverPhoto?.data }

    var withoutPhotos: Self {
        var session = self
        session.photos = []
        return session
    }

    mutating func appendPhoto(_ data: Data) throws {
        let photo = SessionPhoto(position: (photos.last?.position ?? 0) + 1, data: data)
        try SessionPhoto.validate(photos + [photo], for: id)
        photos.append(photo)
    }

    mutating func removePhoto(_ id: UUID) {
        photos.removeAll { $0.id == id }
        if coverPhotoID == id { coverPhotoID = nil }
    }

    mutating func addPlayer(_ playerID: UUID) -> Bool {
        guard !entries.contains(where: { $0.playerID == playerID }) else { return false }
        entries.append(Entry(playerID: playerID))
        return true
    }

    mutating func removeEntry(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    // Saving and switching formats must reveal the same field in editor order.
    var blockingSubtotal: SubtotalField? {
        guard scoreFormat == .breakdown else { return nil }
        for entry in entries {
            if let category = scoreCategories.first(where: { entry.subtotal(for: $0.id) == .invalid }) {
                return SubtotalField(entryID: entry.id, categoryID: category.id)
            }
        }
        return nil
    }

    func breakdownTotal(for entry: Entry) -> Decimal? {
        var total = Decimal.zero
        var hasSubtotal = false
        for category in scoreCategories {
            switch entry.subtotal(for: category.id) {
            case .blank:
                continue
            case .points(let points):
                total += Decimal(points)
                hasSubtotal = true
            case .invalid:
                return nil
            }
        }
        return hasSubtotal ? total : nil
    }

    func finalScore(for entry: Entry) -> String? {
        switch scoreFormat {
        case .single:
            return entry.score.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : entry.score
        case .breakdown:
            return breakdownTotal(for: entry)?.formatted()
        }
    }

    mutating func removeScoreCategory(_ id: UUID) {
        scoreCategories.removeAll { $0.id == id }
        for index in entries.indices {
            entries[index].subtotals.removeValue(forKey: id)
        }
    }

    mutating func selectGame(_ suggestion: GameTitleSuggestion) {
        // Different editions can have the same name, and a linked title can be renamed.
        let current = GameTitleSuggestion(name: game, bgdb: bgdb)
        let retained = current.id == suggestion.id ? expansions : []
        game = suggestion.name
        bgdb = suggestion.bgdb
        expansions = retained
    }

    static func recentTitles(in sessions: [GameSession], matching query: String) -> [GameTitleSuggestion] {
        let foldedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil)
        var seen: Set<GameTitleSuggestion.ID> = []
        var titles: [GameTitleSuggestion] = []
        // Stable sorting keeps the saved order when sessions share a date.
        for session in sessions.sorted(by: { $0.date > $1.date }) {
            let title = session.game.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: .caseInsensitive, locale: nil)
            guard !title.isEmpty, foldedQuery.isEmpty || title.contains(foldedQuery) else { continue }
            let suggestion = GameTitleSuggestion(name: session.game, bgdb: session.bgdb)
            guard seen.insert(suggestion.id).inserted else { continue }
            titles.append(suggestion)
            if titles.count == 3 { break }
        }
        return titles
    }

    func playAgainDraft() -> GameSession {
        GameSession(game: game, bgdb: bgdb, entries: entries.map { Entry(playerID: $0.playerID) })
    }
}

// Journals written before score breakdowns omit the new keys.
extension Entry {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        playerID = try container.decode(UUID.self, forKey: .playerID)
        score = try container.decode(String.self, forKey: .score)
        isWinner = try container.decode(Bool.self, forKey: .isWinner)
        subtotals = try container.decodeIfPresent([UUID: String].self, forKey: .subtotals) ?? [:]
    }
}

extension GameSession {
    private enum LegacyPhotoKey: String, CodingKey { case photo }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        game = try container.decode(String.self, forKey: .game)
        bgdb = try container.decodeIfPresent(BGDBReference.self, forKey: .bgdb)
        expansions = try container.decodeIfPresent([SessionExpansion].self, forKey: .expansions) ?? []
        date = try container.decode(Date.self, forKey: .date)
        entries = try container.decode([Entry].self, forKey: .entries)
        rating = try container.decode(Int.self, forKey: .rating)
        notes = try container.decode(String.self, forKey: .notes)
        if let gallery = try container.decodeIfPresent([SessionPhoto].self, forKey: .photos) {
            photos = gallery.sorted(by: SessionPhoto.precedes)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyPhotoKey.self)
            if let photo = try legacy.decodeIfPresent(Data.self, forKey: .photo) {
                photos = [.legacy(photo, sessionID: id)]
            }
        }
        try SessionPhoto.validate(photos, for: id)
        coverPhotoID = try container.decodeIfPresent(UUID.self, forKey: .coverPhotoID)
        scoreFormat = try container.decodeIfPresent(ScoreFormat.self, forKey: .scoreFormat) ?? .single
        scoreCategories = try container.decodeIfPresent([ScoreCategory].self, forKey: .scoreCategories) ?? []
    }
}

enum SessionFilter {
    case gameTitle(String)
}

enum SessionOutcome: CaseIterable {
    case wins, losses
}

enum SessionDatePreset: CaseIterable {
    case lastWeek, lastMonth, lastYear

    func dates(through date: Date, calendar: Calendar) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: date)
        let period: Calendar.Component = switch self {
        case .lastWeek: .weekOfYear
        case .lastMonth: .month
        case .lastYear: .year
        }
        // Start the day after the cutoff so Last Week includes seven local dates.
        guard let cutoff = calendar.date(byAdding: period, value: -1, to: today),
              let start = calendar.date(byAdding: .day, value: 1, to: cutoff) else {
            return today...today
        }
        return calendar.startOfDay(for: start)...today
    }
}

enum SessionDateFilter {
    case range(ClosedRange<Date>)
    case preset(SessionDatePreset)

    func dates(through date: Date, calendar: Calendar) -> ClosedRange<Date> {
        switch self {
        case .range(let dates): dates
        case .preset(let preset): preset.dates(through: date, calendar: calendar)
        }
    }
}

extension ClosedRange where Bound == Date {
    func includesDay(of date: Date, calendar: Calendar) -> Bool {
        calendar.compare(date, to: lowerBound, toGranularity: .day) != .orderedAscending &&
        calendar.compare(date, to: upperBound, toGranularity: .day) != .orderedDescending
    }
}

struct SessionFilters {
    var gameTitle: String?
    var outcome: SessionOutcome?
    var playerID: UUID?
    var playDate: SessionDateFilter?
    var sharedOnly = false

    var count: Int {
        [gameTitle != nil, outcome != nil, playerID != nil, playDate != nil, sharedOnly].filter { $0 }.count
    }

    var isEmpty: Bool { count == 0 }

    func sessions(in journal: JournalData, calendar: Calendar, now: Date = .now) -> [GameSession] {
        guard !sharedOnly else { return [] }
        let myID = journal.players.first(where: \.isMe)?.id
        let playDates = playDate?.dates(through: now, calendar: calendar)
        return journal.sessionsNewestFirst(matching: gameTitle.map(SessionFilter.gameTitle)).filter { session in
            if let playerID, !session.entries.contains(where: { $0.playerID == playerID }) { return false }
            if let playDates, !playDates.includesDay(of: session.date, calendar: calendar) { return false }
            guard let outcome else { return true }
            guard let myID, session.entries.contains(where: { $0.playerID == myID }),
                  session.entries.contains(where: \.isWinner) else { return false }
            let won = session.entries.contains { $0.playerID == myID && $0.isWinner }
            return outcome == .wins ? won : !won
        }
    }
}

struct JournalData: Codable {
    var players: [Player] = [Player(name: Player.defaultSelfName, isMe: true)]
    var sessions: [GameSession] = []
    var sync: JournalSyncMetadata?
    // Local to this journal. Older files have no offer marker.
    var hasOfferedSync: Bool?
    // Only recipient-scoped row hashes and local, non-profile player IDs.
    var sharedPlayerLinks: [String: UUID]?
    // Local to this journal, never part of a CloudKit record. Missing on older installs.
    var hasRenamedLocally: Bool?

    func sessions(in window: Range<Date>?) -> [GameSession] {
        guard let window else { return sessions }
        return sessions.filter { window.contains($0.date) }
    }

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

    func sessionGameTitles(including sharedTitles: [String] = []) -> [String] {
        var seen = Set<String>()
        return (sessionsNewestFirst().map(\.game) + sharedTitles).compactMap { game -> String? in
            let title = Self.gameTitleLabel(game)
            guard !title.isEmpty, seen.insert(Self.gameTitleKey(title)).inserted else { return nil }
            return title
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func gameTitleKey(_ title: String) -> String {
        gameTitleLabel(title)
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func gameTitleLabel(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

struct JournalSyncMetadata: Codable {
    var account: String?
    var enabled = false
    var versions: [String: JournalVersion] = [:]
}

struct JournalVersion: Codable, Comparable {
    let revision: Int64
    let edit: UUID
    var deleted = false

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.deleted != rhs.deleted { return rhs.deleted }
        if lhs.revision != rhs.revision { return lhs.revision < rhs.revision }
        return lhs.edit.uuidString < rhs.edit.uuidString
    }

    static func next(after previous: Self?, deleted: Bool = false) -> Self {
        Self(revision: (previous?.revision ?? 0) + 1, edit: UUID(), deleted: deleted)
    }
}

/// One confirmed play, derived from a visible recap. It cannot be saved as a journal session.
struct SharedPlay: Identifiable, Equatable {
    let id: String
    let game: String
    let date: Date
    let playerCount: Int
    let winnerCount: Int
    let won: Bool
    var companionIDs: Set<UUID> = []

    var outcome: SessionOutcome? { winnerCount == 0 ? nil : (won ? .wins : .losses) }

    var resultLabel: String {
        switch outcome {
        case .wins: winnerCount > 1 ? String(localized: "Shared win") : String(localized: "Win")
        case .losses: String(localized: "Loss")
        case nil: String(localized: "No winner recorded")
        }
    }
}

struct PlayerStats {
    var played: Int
    var wins: Int
    var decided: Int
    var rate: String { decided == 0 ? "—" : "\(Int((Double(wins) / Double(decided) * 100).rounded()))%" }
    static func calculate(_ playerID: UUID, sessions: [GameSession], shared: [SharedPlay] = []) -> PlayerStats {
        let played = sessions.filter { $0.entries.contains { $0.playerID == playerID } }
        let decided = played.filter { $0.entries.contains(where: \.isWinner) }
        let wins = decided.filter { $0.entries.contains { $0.playerID == playerID && $0.isWinner } }
        return .init(played: played.count + shared.count,
                     wins: wins.count + shared.filter { $0.outcome == .wins }.count,
                     decided: decided.count + shared.filter { $0.outcome != nil }.count)
    }

    static func companionCount(_ playerID: UUID, sessions: [GameSession], shared: [SharedPlay] = []) -> Int {
        let logged = companionSessionCounts(playerID, sessions: sessions)
        return Set(logged.keys).union(sharedCompanionCounts(playerID, shared: shared).keys).count
    }

    static func sharedCompanionCounts(_ playerID: UUID, shared: [SharedPlay]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        var seen = Set<String>()
        for play in shared where seen.insert(play.id).inserted {
            for companion in play.companionIDs where companion != playerID {
                counts[companion, default: 0] += 1
            }
        }
        return counts
    }

    static func companionSessionCounts(_ playerID: UUID, sessions: [GameSession]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for session in sessions where session.entries.contains(where: { $0.playerID == playerID }) {
            for companion in Set(session.entries.map(\.playerID)) where companion != playerID {
                counts[companion, default: 0] += 1
            }
        }
        return counts
    }
}

struct HistorySummary {
    let window: Range<Date>
    let today: Date
    let stats: PlayerStats
    let companionCount: Int

    var start: Date { window.lowerBound }

    init(playerID: UUID, sessions: [GameSession], now: Date, calendar: Calendar, shared: [SharedPlay] = []) {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -29, to: today) ?? today)
        let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: today) ?? today)
        let window = start..<tomorrow
        let recentSessions = sessions.filter { window.contains($0.date) }

        self.window = window
        self.today = today
        let recentShared = shared.filter { window.contains($0.date) }
        stats = PlayerStats.calculate(playerID, sessions: recentSessions, shared: recentShared)
        companionCount = PlayerStats.companionCount(playerID, sessions: recentSessions, shared: recentShared)
    }
}

struct GameTitleGroup: Identifiable {
    let id: String
    let title: String
    let sessions: [GameSession]
    let shared: [SharedPlay]
    let stats: PlayerStats

    static func all(in sessions: [GameSession], playerID: UUID, shared: [SharedPlay] = []) -> [Self] {
        let logged = Dictionary(grouping: sessions) { JournalData.gameTitleKey($0.game) }
        let received = Dictionary(grouping: shared) { JournalData.gameTitleKey($0.game) }
        return Set(logged.keys).union(received.keys)
            .compactMap { Self(id: $0, sessions: logged[$0] ?? [], playerID: playerID, shared: received[$0] ?? []) }
            .sorted { lhs, rhs in
                let order = lhs.title.localizedStandardCompare(rhs.title)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
    }

    static func find(_ id: String, in sessions: [GameSession], playerID: UUID, shared: [SharedPlay] = []) -> Self? {
        Self(id: id, sessions: sessions.filter { JournalData.gameTitleKey($0.game) == id }, playerID: playerID,
             shared: shared.filter { JournalData.gameTitleKey($0.game) == id })
    }

    private init?(id: String, sessions: [GameSession], playerID: UUID, shared: [SharedPlay]) {
        guard !id.isEmpty else { return nil }
        let newestFirst = sessions.sorted { lhs, rhs in
            if lhs.date == rhs.date { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.date > rhs.date
        }
        let newestShared = shared.max { $0.date < $1.date }
        let newestTitle: String
        if let newest = newestFirst.first, newest.date >= (newestShared?.date ?? .distantPast) {
            newestTitle = newest.game
        } else if let newestShared {
            newestTitle = newestShared.game
        } else {
            return nil
        }
        self.id = id
        title = JournalData.gameTitleLabel(newestTitle)
        self.sessions = newestFirst
        self.shared = shared
        stats = PlayerStats.calculate(playerID, sessions: sessions, shared: shared)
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
        let sharedCount: Int?

        init(leadersOf candidates: [(name: String, count: Int, shared: Int)]) {
            let maximum = candidates.map(\.count).max() ?? 0
            let leaders = candidates.filter { $0.count == maximum }
            let sources = Set(leaders.map(\.shared))
            sharedCount = sources.count == 1 ? sources.first : nil
            names = leaders.map(\.name).sorted { lhs, rhs in
                let order = lhs.localizedStandardCompare(rhs)
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            }
            count = maximum
        }
    }

    let weeks: [Week]
    let mostPlayedGame: Highlight
    let mostPlayedWith: Highlight

    init(journal: JournalData, playerID: UUID, calendar: Calendar, today: Date, shared: [SharedPlay] = []) {
        let played = journal.sessions.filter { session in
            session.entries.contains { $0.playerID == playerID }
        }
        let activity = played.map { (game: $0.game, date: $0.date) } + shared.map { (game: $0.game, date: $0.date) }
        weeks = Self.weeklyActivity(activity.map(\.date), calendar: calendar, today: today)

        let titles = Dictionary(grouping: activity.sorted { $0.date > $1.date }) { JournalData.gameTitleKey($0.game) }
        mostPlayedGame = Highlight(leadersOf: titles.compactMap { key, sessions in
            guard !key.isEmpty, let newest = sessions.first else { return nil }
            return (JournalData.gameTitleLabel(newest.game), sessions.count, 0)
        })

        let logged = PlayerStats.companionSessionCounts(playerID, sessions: played)
        let linked = PlayerStats.sharedCompanionCounts(playerID, shared: shared)
        let counts = logged.merging(linked, uniquingKeysWith: +)
        mostPlayedWith = Highlight(leadersOf: journal.players.compactMap { player in
            guard let count = counts[player.id], !player.isMe else { return nil }
            let name = linked.isEmpty ? player.name : player.displayName(in: journal.players)
            return (name, count, linked[player.id, default: 0])
        })
    }

    private static func weeklyActivity(_ dates: [Date], calendar: Calendar, today: Date) -> [Week] {
        guard let current = calendar.dateInterval(of: .weekOfYear, for: today)?.start,
              let tomorrow = calendar.dateInterval(of: .day, for: today)?.end else { return [] }

        let starts = (0..<weekCount).reversed().compactMap { offset in
            // Recover the calendar boundary even when a week starts on a daylight saving transition.
            calendar.date(byAdding: .weekOfYear, value: -offset, to: current)
                .flatMap { calendar.dateInterval(of: .weekOfYear, for: $0)?.start }
        }
        guard let earliest = starts.first else { return [] }

        var counts: [Date: Int] = [:]
        for date in dates where date >= earliest && date < tomorrow {
            if let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start {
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
        let score: String?
        let isWinner: Bool

        var hasScore: Bool { score != nil }
    }

    let game: String
    let rows: [Row]
    let winnerCount: Int

    var winnerLabel: String { winnerCount > 1 ? "Co-winner" : "Winner" }

    init(session: GameSession, playerName: (UUID) -> String) {
        game = session.game
        rows = session.entries.map { entry in
            Row(id: entry.id, name: playerName(entry.playerID), score: session.finalScore(for: entry), isWinner: entry.isWinner)
        }
        winnerCount = rows.filter(\.isWinner).count
    }

    func accessibilitySummary(includesPhoto: Bool) -> String {
        var parts = [game]
        for row in rows {
            parts.append(row.name)
            parts.append(row.score ?? "No score")
            if row.isWinner { parts.append(winnerLabel) }
        }
        if winnerCount == 0 { parts.append("No winner recorded") }
        parts.append(includesPhoto ? "Session photo included" : "Session photo excluded")
        return parts.joined(separator: ". ")
    }
}
