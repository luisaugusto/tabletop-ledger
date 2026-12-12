import Foundation
let me = Player(name: "Me", isMe: true)
let friend = Player(name: "Alex")
let both = GameSession(game: "Tie", entries: [Entry(playerID: me.id, isWinner: true), Entry(playerID: friend.id, isWinner: true)])
let loss = GameSession(game: "Loss", entries: [Entry(playerID: me.id), Entry(playerID: friend.id, isWinner: true)])
let undecided = GameSession(game: "No result", entries: [Entry(playerID: me.id), Entry(playerID: friend.id)])
let stats = PlayerStats.calculate(me.id, sessions: [both, loss, undecided])
assert(stats.played == 3 && stats.wins == 1 && stats.decided == 2 && stats.rate == "50%")
assert(PlayerStats.calculate(friend.id, sessions: [both, loss]).rate == "100%")
assert(PlayerStats.calculate(me.id, sessions: [undecided]).rate == "—")
var withPhoto = both
withPhoto.photo = Data([0xFF, 0xD8, 0xFF, 0xE0])
let journal = JournalData(players: [me, friend], sessions: [withPhoto, loss, undecided])
let data = try JSONEncoder().encode(journal)
let roundtrip = try JSONDecoder().decode(JournalData.self, from: data)
assert(roundtrip.sessions == journal.sessions && roundtrip.players == journal.players)
assert(roundtrip.sessions[0].photo == withPhoto.photo)
let scratchPath = CommandLine.arguments.dropFirst().first ?? NSTemporaryDirectory()
let url = URL(fileURLWithPath: scratchPath, isDirectory: true).appendingPathComponent(UUID().uuidString)
try data.write(to: url, options: .atomic)
let disk = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
assert(disk.sessions[0].photo == withPhoto.photo)
try FileManager.default.removeItem(at: url)
print("PASS: photo byte persistence, atomic disk read/write, multiple winners, loss, no-result exclusion, empty denominator, JSON round-trip")

func testGameTitleGroups() {
    let recent = Date(timeIntervalSince1970: 1_700_000_000)
    let earlier = recent.addingTimeInterval(-86_400)
    let first = GameSession(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                            game: "\n Fable\u{00a0}\tFoundry  ", date: recent, entries: both.entries)
    let tied = GameSession(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                           game: "FABLE FOUNDRY", date: recent, entries: loss.entries)
    let third = GameSession(game: "fable     foundry", date: earlier,
                            entries: [Entry(playerID: me.id, isWinner: true)])
    let guest = GameSession(game: "Fable Foundry", date: earlier.addingTimeInterval(-1),
                            entries: [Entry(playerID: friend.id, isWinner: true)])
    let noResult = GameSession(game: "Archipelago Maze", entries: undecided.entries)
    let zeroWins = GameSession(game: "Velvet Spire", entries: loss.entries)
    let blank = GameSession(game: " \n\t ", entries: both.entries)
    let sessions = [blank, zeroWins, tied, guest, first, noResult, third]

    let games = GameTitleGroup.all(in: sessions, playerID: me.id)
    assert(games.map(\.title) == ["Archipelago Maze", "Fable Foundry", "Velvet Spire"])
    assert(games.map(\.id) == ["archipelago maze", "fable foundry", "velvet spire"])
    assert(games.map { $0.stats.rate } == ["—", "67%", "0%"])
    let fable = games[1]
    assert(fable.sessions == [first, tied, third, guest])
    assert(fable.stats.played == 3 && fable.stats.decided == 3 && fable.stats.wins == 2)
    assert(GameTitleGroup.find(fable.id, in: sessions, playerID: me.id)?.sessions == fable.sessions)
    assert(GameTitleGroup.find(fable.id, in: [guest], playerID: me.id)?.stats.rate == "—")
    assert(GameTitleGroup.find(fable.id, in: [noResult, zeroWins], playerID: me.id) == nil)
    assert(GameTitleGroup.all(in: [], playerID: me.id).isEmpty)
    assert(GameTitleGroup.all(in: [blank], playerID: me.id).isEmpty)
}

testGameTitleGroups()
print("PASS: normalized titles, title and session ordering, group totals and rates, missing history, empty ledger")

let buildings = ScoreCategory(name: "Buildings")
let milestones = ScoreCategory(name: "Milestones")
let penalties = ScoreCategory(name: "Penalties")
var breakdown = GameSession(
    entries: [Entry(playerID: me.id, score: "2nd", isWinner: true)],
    scoreFormat: .breakdown,
    scoreCategories: [buildings, milestones, penalties]
)
assert(breakdown.finalScore(for: breakdown.entries[0]) == nil, "Every subtotal is blank")
breakdown.entries[0].subtotals[buildings.id] = "0"
assert(breakdown.breakdownTotal(for: breakdown.entries[0]) == 0, "Explicit zero is a score")
breakdown.entries[0].subtotals = [buildings.id: "4", penalties.id: "−4"]
assert(breakdown.finalScore(for: breakdown.entries[0]) == "0", "Entered subtotals sum to zero")
breakdown.entries[0].subtotals = [buildings.id: " 36 ", milestones.id: "+0", penalties.id: "-4"]
assert(breakdown.finalScore(for: breakdown.entries[0]) == "32", "Signed subtotals add up")
for invalid in ["-", "1.5", "text", "\(Int.max)0"] {
    breakdown.entries[0].subtotals[penalties.id] = invalid
    assert(breakdown.entries[0].subtotal(for: penalties.id) == .invalid)
    assert(breakdown.finalScore(for: breakdown.entries[0]) == nil, "Invalid subtotal masks the total")
}
breakdown.entries[0].subtotals = [buildings.id: String(Int.max), milestones.id: "1", penalties.id: "-1"]
assert(breakdown.breakdownTotal(for: breakdown.entries[0]) == Decimal(Int.max), "Totals avoid intermediate overflow")
breakdown.entries[0].subtotals = [buildings.id: "36", milestones.id: "0", penalties.id: "-4"]
breakdown.scoreFormat = .single
assert(breakdown.finalScore(for: breakdown.entries[0]) == "2nd", "Single scores keep their original text")
breakdown.scoreFormat = .breakdown
breakdown.scoreCategories[0].name = "Structures"
assert(breakdown.finalScore(for: breakdown.entries[0]) == "32", "Renaming keeps the subtotal")
breakdown.removeScoreCategory(penalties.id)
assert(breakdown.entries[0].subtotals[penalties.id] == nil)
assert(breakdown.finalScore(for: breakdown.entries[0]) == "36", "Removal recomputes the total")
assert(breakdown.entries[0].isWinner, "Score changes keep the selected winner")
print("PASS: score parsing, blank and zero totals, signed sums, overflow, format switching, category rename and removal")

let scoringReplay = breakdown.playAgainDraft()
assert(scoringReplay.scoreFormat == .single && scoringReplay.scoreCategories.isEmpty, "Replay starts with the default scoring format")
assert(scoringReplay.entries.map(\.playerID) == breakdown.entries.map(\.playerID), "Replay keeps the players")
assert(scoringReplay.entries.allSatisfy { $0.score.isEmpty && $0.subtotals.isEmpty && !$0.isWinner }, "Replay clears both kinds of scores and the winner")
assert(breakdown.finalScore(for: breakdown.entries[0]) == "36", "Replay leaves the source breakdown intact")
print("PASS: Play Again from a scored breakdown creates a draft with fresh scoring")

let older = Date(timeIntervalSince1970: 1)
let tied = Date(timeIntervalSince1970: 2)
let newest = Date(timeIntervalSince1970: 3)
let history = [
    GameSession(game: "north star", date: older),
    GameSession(game: "Hillstar Station", date: tied),
    GameSession(game: "Starfall Ferry", date: tied),
    GameSession(game: "Starlight Woods", date: older),
    GameSession(game: "\t\n ", date: newest),
    GameSession(game: "  North Star \n", date: newest),
    GameSession(game: "Cloud Orchard", date: newest),
    GameSession(game: "hillstar station", date: tied)
]
assert(GameSession.recentTitles(in: history, matching: " \n") ==
       ["  North Star \n", "Cloud Orchard", "Hillstar Station"])
assert(GameSession.recentTitles(in: history, matching: " StAr\t") ==
       ["  North Star \n", "Hillstar Station", "Starfall Ferry"])
assert(GameSession.recentTitles(in: history, matching: "NORTH STAR") == ["  North Star \n"])
assert(GameSession.recentTitles(in: history, matching: "hillstar") == ["Hillstar Station"])
assert(GameSession.recentTitles(in: history, matching: "unplayed game").isEmpty)
assert(GameSession.recentTitles(in: [], matching: "").isEmpty)
print("PASS: recent title substring and empty-query matching, original spelling, stable date order, deduplication, limit, empty and unmatched history")

let endpoint = "https://catalog.invalid/search"
let client = BoardGameGeekClient(endpoint: endpoint)!
let query = "Paper & Rain? 紙"
let request = try client.searchRequest(for: query)
let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: String]
assert(request.url?.absoluteString == endpoint && request.httpMethod == "POST")
assert(request.allHTTPHeaderFields == ["Content-Type": "application/json"])
assert(payload == ["query": query])
for invalidEndpoint in ["", "http://catalog.invalid/search", "https://user@catalog.invalid/search",
                        "https://catalog.invalid/search?token=placeholder", "https://catalog.invalid/search#fragment"] {
    assert(BoardGameGeekClient(endpoint: invalidEndpoint) == nil)
}
print("PASS: catalog proxy request uses HTTPS and sends only the title, without authentication or URL parameters")

private actor CatalogSearchStub {
    private let replies: [(status: Int, retryAfter: String?)]
    private(set) var attempts: [(request: URLRequest, time: ContinuousClock.Instant)] = []

    init(_ replies: [(status: Int, retryAfter: String?)]) {
        self.replies = replies
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        let index = attempts.count
        attempts.append((request, .now))
        guard index < replies.count else { throw URLError(.resourceUnavailable) }
        let (status, retryAfter) = replies[index]
        let headers = retryAfter.map { ["Retry-After": $0] }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        let data = Data(#"{"results":[{"id":9100001,"title":"Paper & Rain? 紙","year":2026}]}"#.utf8)
        return (data, response)
    }
}

private let throttled = CatalogSearchStub([(429, "1"), (429, "2"), (200, nil)])
let matches = try await client.search(query) { try await throttled.send($0) }
let attempts = await throttled.attempts
assert(attempts.count == 3 && attempts.allSatisfy { $0.request == request })
assert(attempts[0].time.duration(to: attempts[1].time) >= .seconds(1))
assert(attempts[1].time.duration(to: attempts[2].time) >= .seconds(2))
assert(matches.count == 1 && matches[0].id == 9_100_001 && matches[0].title == query && matches[0].year == 2026)
print("PASS: catalog search honors each Retry-After delay and returns results for the same query")

private let cancelled = CatalogSearchStub([(429, "30")])
let (firstResponse, responseContinuation) = AsyncStream<Void>.makeStream()
let supersededSearch = Task {
    defer { responseContinuation.finish() }
    return try await client.search(query) { request in
        let response = try await cancelled.send(request)
        responseContinuation.yield(())
        return response
    }
}
var responses = firstResponse.makeAsyncIterator()
_ = await responses.next()
try await Task.sleep(for: .milliseconds(50))
supersededSearch.cancel()
do {
    _ = try await supersededSearch.value
    preconditionFailure("Expected the throttled search to be cancelled")
} catch is CancellationError {
    let attempts = await cancelled.attempts
    assert(attempts.count == 1)
    assert(attempts[0].time.duration(to: .now) < .seconds(30))
}
print("PASS: cancelling a throttled catalog search interrupts the delay and stops further requests")

let unavailableResponses: [(Int, String?)] = [(429, nil), (429, "soon"), (429, "0"), (503, "1")]
for response in unavailableResponses {
    let stub = CatalogSearchStub([response])
    do {
        _ = try await client.search(query) { try await stub.send($0) }
        preconditionFailure("Expected an unavailable catalog response to throw")
    } catch let error as URLError {
        assert(error.code == .badServerResponse)
    }
    let attempts = await stub.attempts
    assert(attempts.count == 1)
}
print("PASS: unavailable responses and throttling without a usable delay fail after one request")

let firstPlay = GameSession(game: "North Star", date: older, entries: [Entry(playerID: me.id)])
let repeatPlay = GameSession(game: "  north  STAR\t", date: tied, entries: [Entry(playerID: friend.id)])
let sameDatePlay = GameSession(game: "North Star", date: tied, entries: [Entry(playerID: me.id)])
let differentGame = GameSession(game: "North Star Duel", date: newest)
let browserJournal = JournalData(players: [me, friend], sessions: [firstPlay, repeatPlay, differentGame, sameDatePlay])

assert(browserJournal.sessionsNewestFirst() == [differentGame, repeatPlay, sameDatePlay, firstPlay])
assert(browserJournal.sessionsNewestFirst(matching: .gameTitle("North Star")) == [repeatPlay, sameDatePlay, firstPlay])
assert(browserJournal.sessionsNewestFirst(matching: .gameTitle("Unplayed game")).isEmpty)
assert(JournalData().sessionsNewestFirst().isEmpty)
print("PASS: all sessions by play date, same-date order, repeat plays, normalized game filter, and empty results")

var playCalendar = Calendar(identifier: .gregorian)
playCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func playDate(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    playCalendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
}

let friendWithSameName = Player(name: friend.name)
let myWin = Entry(playerID: me.id, isWinner: true)
let friendWin = Entry(playerID: friend.id, isWinner: true)
let sharedOnFrom = GameSession(game: " pine\t CIRCUIT ", date: playDate(7, 0), entries: [myWin, friendWin])
let winOnThrough = GameSession(game: "Pine Circuit", date: playDate(8, 23, 59), entries: [myWin, Entry(playerID: friend.id)])
let winBefore = GameSession(game: "Pine Circuit", date: playDate(6, 23, 59), entries: [myWin, friendWin])
let winAfter = GameSession(game: "Pine Circuit", date: playDate(9, 0), entries: [myWin, friendWin])
let otherTitle = GameSession(game: "Pine Circuit Duel", date: playDate(8, 16), entries: [myWin, friendWin])
let otherPlayer = GameSession(game: "Pine Circuit", date: playDate(8, 14), entries: [myWin, Entry(playerID: friendWithSameName.id)])
let noWinner = GameSession(game: "Pine Circuit", date: playDate(8, 12), entries: [Entry(playerID: me.id), Entry(playerID: friend.id)])
let lost = GameSession(game: "Pine Circuit", date: playDate(8, 10), entries: [Entry(playerID: me.id), friendWin])
let absent = GameSession(game: "Pine Circuit", date: playDate(8, 8), entries: [friendWin])
let filterJournal = JournalData(players: [friend, friendWithSameName, me], sessions: [
    winBefore, sharedOnFrom, winOnThrough, winAfter, otherTitle, otherPlayer, noWinner, lost, absent
])

assert(filterJournal.sessionGameTitles == ["Pine Circuit", "Pine Circuit Duel"])
let allFilters = SessionFilters(gameTitle: "PINE  circuit", outcome: .wins, playerID: friend.id,
                                playDates: playDate(7, 12)...playDate(8, 12))
assert(allFilters.count == 4)
assert(allFilters.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, sharedOnFrom])

var filtered = allFilters
filtered.outcome = .losses
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [lost])
filtered.outcome = nil
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, noWinner, lost, absent, sharedOnFrom])
filtered.playDates = playDate(8, 12)...playDate(8, 12)
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, noWinner, lost, absent])

let noMarkedCurrentPlayer = JournalData(players: [friend], sessions: [absent])
assert(SessionFilters(outcome: .wins).sessions(in: noMarkedCurrentPlayer, calendar: playCalendar).isEmpty)
assert(SessionFilters(outcome: .losses).sessions(in: noMarkedCurrentPlayer, calendar: playCalendar).isEmpty)
assert(SessionFilters().sessions(in: noMarkedCurrentPlayer, calendar: playCalendar) == [absent])
print("PASS: combined filters, normalized choices, player identity, shared wins, losses, undecided and absent outcomes, and inclusive local dates across daylight saving")

func date(in calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

var mondayCalendar = Calendar(identifier: .gregorian)
mondayCalendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
mondayCalendar.firstWeekday = 2
let today = date(in: mondayCalendar, 2027, 1, 4, hour: 12)
let boundaryJournal = JournalData(players: [me, friend], sessions: [
    GameSession(date: date(in: mondayCalendar, 2026, 10, 18, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 10, 19), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 11, 1, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 11, 2), entries: [Entry(playerID: me.id), Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2026, 11, 2), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: mondayCalendar, 2027, 1, 4, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: today, entries: [Entry(playerID: friend.id)]),
    GameSession(date: date(in: mondayCalendar, 2027, 1, 5), entries: [Entry(playerID: me.id)])
])
let weekly = MeProfileStats(journal: boundaryJournal, playerID: me.id, calendar: mondayCalendar, today: today).weeks
assert(weekly.map(\.count) == [1, 1, 2, 0, 0, 0, 0, 0, 0, 0, 0, 1])
assert(weekly.first?.start == date(in: mondayCalendar, 2026, 10, 19))
assert(weekly.last?.start == date(in: mondayCalendar, 2027, 1, 4))

var sundayCalendar = Calendar(identifier: .gregorian)
sundayCalendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
sundayCalendar.firstWeekday = 1
let transitionDay = date(in: sundayCalendar, 2018, 11, 4, hour: 12)
let transitionJournal = JournalData(players: [me], sessions: [
    GameSession(date: date(in: sundayCalendar, 2018, 10, 28), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: sundayCalendar, 2018, 11, 4, hour: 23, minute: 59), entries: [Entry(playerID: me.id)]),
    GameSession(date: date(in: sundayCalendar, 2018, 11, 5), entries: [Entry(playerID: me.id)])
])
let transition = MeProfileStats(journal: transitionJournal, playerID: me.id, calendar: sundayCalendar, today: transitionDay)
assert(transition.weeks.count == 12 && transition.weeks.suffix(2).map(\.count) == [1, 1])
assert(transition.weeks.last?.start == date(in: sundayCalendar, 2018, 11, 4, hour: 1))
assert(transition.mostPlayedGame.names.isEmpty && transition.mostPlayedWith.names.isEmpty)
let emptyProfile = MeProfileStats(journal: JournalData(), playerID: me.id, calendar: mondayCalendar, today: today)
assert(emptyProfile.weeks.map(\.count) == Array(repeating: 0, count: 12))
assert(emptyProfile.mostPlayedGame.count == 0 && emptyProfile.mostPlayedWith.count == 0)
print("PASS: 12-week Me activity, sparse and empty weeks, play dates, calendar and year boundaries, midnight daylight saving, and tomorrow exclusion")

let firstLinden = Player(name: "Linden")
let secondLinden = Player(name: "Linden")
let sable = Player(name: "Sable")
let unknown = UUID()
let highlightsJournal = JournalData(players: [me, firstLinden, secondLinden, sable], sessions: [
    GameSession(game: "copper viaduct", date: older, entries: [me.id, firstLinden.id, firstLinden.id, sable.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: " Copper\n Viaduct ", date: newest, entries: [me.id, firstLinden.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: "meridian grove", date: older, entries: [me.id, secondLinden.id, sable.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: "Meridian Grove", date: newest, entries: [me.id, secondLinden.id, unknown].map { Entry(playerID: $0) }),
    GameSession(game: " \t\n ", date: tied, entries: [Entry(playerID: me.id), Entry(playerID: unknown)]),
    GameSession(game: "Copper Viaduct", date: newest, entries: [Entry(playerID: sable.id)])
])
let highlights = MeProfileStats(journal: highlightsJournal, playerID: me.id, calendar: mondayCalendar, today: today)
assert(highlights.weeks.allSatisfy { $0.count == 0 })
assert(highlights.mostPlayedGame.names == ["Copper Viaduct", "Meridian Grove"] && highlights.mostPlayedGame.count == 2)
assert(highlights.mostPlayedWith.names == ["Linden", "Linden", "Sable"] && highlights.mostPlayedWith.count == 2)
print("PASS: all-time game and companion ties, shared title normalization, newest cleaned spelling, duplicate companion names, and one play per ID per session")

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
func localDate(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2025, month: month, day: day, hour: hour))!
}

let secondFriend = Player(name: "Synthetic second companion")
let other = Player(name: "Synthetic other player")
func play(on date: Date, with companion: Player, winner: Player? = nil) -> GameSession {
    GameSession(date: date, entries: [Entry(playerID: me.id, isWinner: winner?.id == me.id),
                                     Entry(playerID: companion.id, isWinner: winner?.id == companion.id)])
}

let firstDay = localDate(2, 8)
let nextDay = localDate(3, 10)
let now = localDate(3, 9, hour: 12)
let outsideWindow = [
    play(on: firstDay.addingTimeInterval(-1), with: other, winner: other),
    play(on: nextDay, with: other, winner: other)
]
let windowPlays = [
    play(on: firstDay, with: friend, winner: me),
    play(on: nextDay.addingTimeInterval(-1), with: friend, winner: friend),
    play(on: localDate(3, 5), with: secondFriend),
    GameSession(date: now, entries: [Entry(playerID: other.id, isWinner: true)])
]
let summary = HistorySummary(playerID: me.id, sessions: windowPlays + outsideWindow, now: now, calendar: calendar)
assert(summary.start == firstDay && summary.today == localDate(3, 9))
assert(summary.stats.played == 3 && summary.companionCount == 2)
assert(summary.stats.decided == 2 && summary.stats.rate == "50%")
let emptySummary = HistorySummary(playerID: me.id, sessions: outsideWindow, now: now, calendar: calendar)
assert(emptySummary.stats.played == 0 && emptySummary.companionCount == 0 && emptySummary.stats.rate == "—")
print("PASS: History's inclusive 29-day boundary and exclusive tomorrow across daylight saving, Me's unique companions, decided win rate, and empty window")

var original = withPhoto
original.game = "Synthetic rematch"
original.date = Date(timeIntervalSince1970: 1_700_000_000)
original.rating = 4
original.notes = "Private synthetic notes"
original.entries[0].score = "42"
let beforeReplay = Date()
let replay = original.playAgainDraft()
let afterReplay = Date()
assert(replay.game == original.game && replay.entries.map(\.playerID) == original.entries.map(\.playerID))
assert(Calendar.current.isDate(replay.date, inSameDayAs: beforeReplay) ||
       Calendar.current.isDate(replay.date, inSameDayAs: afterReplay))
assert(replay.entries.allSatisfy { $0.score.isEmpty && !$0.isWinner })
assert(replay.rating == 0 && replay.notes.isEmpty && replay.photo == nil)
let anotherReplay = original.playAgainDraft()
assert(Set([original.id, replay.id, anotherReplay.id]).count == 3)
let allReplayEntries = original.entries + replay.entries + anotherReplay.entries
assert(Set(allReplayEntries.map(\.id)).count == allReplayEntries.count)
assert(PlayerStats.calculate(UUID(), sessions: [both, loss, undecided]).rate == "—")
print("PASS: replay prefills game, players and date and resets all outcomes and identities")

let recapPlayers = [me, friend, Player(name: "Sorrel Lane"), Player(name: "Mika Flint")]
var recapSession = GameSession(game: "The Moonlit Gardens of Brackenridge",
    entries: zip(recapPlayers, ["48", "48", "123456789", " \t "]).map { player, score in
        Entry(playerID: player.id, score: score)
    })
let recapNames = Dictionary(uniqueKeysWithValues: recapPlayers.map { ($0.id, $0.name) })
func recapContent(_ session: GameSession) -> SessionRecapContent {
    SessionRecapContent(session: session) { recapNames[$0] ?? "Unknown player" }
}
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: false) ==
       "The Moonlit Gardens of Brackenridge. Me. 48. Alex. 48. Sorrel Lane. 123456789. Mika Flint. No score. No winner recorded. Session photo excluded")
recapSession.entries[0].score = "1st"
recapSession.entries[0].isWinner = true
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: false) ==
       "The Moonlit Gardens of Brackenridge. Me. 1st. Winner. Alex. 48. Sorrel Lane. 123456789. Mika Flint. No score. Session photo excluded")
recapSession.entries[1].isWinner = true
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: true) ==
       "The Moonlit Gardens of Brackenridge. Me. 1st. Co-winner. Alex. 48. Co-winner. Sorrel Lane. 123456789. Mika Flint. No score. Session photo included")
print("PASS: recap reports blank and long scores, zero, one or multiple winners, and photo opt-in")
