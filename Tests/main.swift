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
let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
try data.write(to: url, options: .atomic)
let disk = try JSONDecoder().decode(JournalData.self, from: Data(contentsOf: url))
assert(disk.sessions[0].photo == withPhoto.photo)
try FileManager.default.removeItem(at: url)
print("PASS: photo byte persistence, atomic disk read/write, multiple winners, loss, no-result exclusion, empty denominator, JSON round-trip")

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
