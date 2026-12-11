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
