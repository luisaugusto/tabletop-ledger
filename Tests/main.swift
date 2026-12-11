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
let scratch = CommandLine.arguments.dropFirst().first ?? NSTemporaryDirectory()
let url = URL(fileURLWithPath: scratch, isDirectory: true).appendingPathComponent(UUID().uuidString)
try data.write(to: url, options: .atomic)
let disk = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
assert(disk.sessions[0].photo == withPhoto.photo)
try FileManager.default.removeItem(at: url)
print("PASS: photo byte persistence, atomic disk read/write, multiple winners, loss, no-result exclusion, empty denominator, JSON round-trip")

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
