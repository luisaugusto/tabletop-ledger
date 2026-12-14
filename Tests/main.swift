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
assert(breakdown.entries[0].subtotal(for: buildings.id) == .blank, "An unset subtotal is blank")
for blank in ["", " \t\n"] {
    breakdown.entries[0].subtotals[buildings.id] = blank
    assert(breakdown.entries[0].subtotal(for: buildings.id) == .blank)
    assert(breakdown.finalScore(for: breakdown.entries[0]) == nil, "Blank input does not score zero")
}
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

func testPlayerSearch() {
    let first = Player(name: "Éta Rill")
    let second = Player(name: "  éta Rill ")
    let third = Player(name: "Raven Bend")
    let fourth = Player(name: "Fern Thicket")
    let fifth = Player(name: "Willow Vale")
    let roster = [me, first, second, third, fourth, fifth]
    let draftOnly = Player(name: "Indigo Bay")
    var players = [draftOnly] + roster
    var search = PlayerSearch()
    let contact = PlayerSearch.Contact(id: "rill-contact", name: "Éta Rill")
    let otherContact = PlayerSearch.Contact(id: "ivy-contact", name: "Ivy Rill")

    let suggestions = search.matches(query: " \t", players: players, journalPlayers: roster,
                                     inGame: [me.id], contacts: [contact])
    assert(suggestions.map(\.id) == [.player(first.id), .player(second.id), .player(third.id)])
    assert(suggestions.map(\.name) == ["Éta Rill (1)", "éta Rill (2)", "Raven Bend"])

    let loading = search.matches(query: "  tA ri\n", players: players, journalPlayers: roster,
                                 inGame: [first.id], contacts: nil)
    assert(loading.map(\.id) == [.player(first.id), .player(second.id)])
    assert(loading.map(\.isInGame) == [true, false])
    let matches = search.matches(query: "  tA ri\n", players: players, journalPlayers: roster,
                                 inGame: [first.id], contacts: [contact, otherContact])
    assert(matches.map(\.id) == [.player(first.id), .player(second.id), .contact(contact.id), .create],
           "Offer Create alongside partial matches from both sources")
    assert(matches.map(\.isInGame) == [true, false, false, false])
    assert(search.player(for: matches[1], in: players) == second)

    let exactContact = search.matches(query: " Ivy rill ", players: players, journalPlayers: roster,
                                       inGame: [], contacts: [otherContact])
    assert(exactContact.map(\.id) == [.contact(otherContact.id)])

    let selectedContact = search.player(for: matches[2], in: players)
    assert(selectedContact.name == contact.name && !players.contains(selectedContact))
    players.append(selectedContact)
    let seated = search.matches(query: "eta rill", players: players, journalPlayers: roster,
                                inGame: [first.id, selectedContact.id], contacts: [contact])
    assert(seated.map(\.id) == [.player(first.id), .player(second.id), .contact(contact.id)])
    assert(seated.map(\.isInGame) == [true, false, true])
    assert(seated.last?.name == "Éta Rill (3)")
    let removed = search.matches(query: "eta rill", players: players, journalPlayers: roster,
                                 inGame: [first.id], contacts: [contact])
    assert(removed.last?.isInGame == false)
    assert(search.player(for: removed[2], in: players) == selectedContact)
    let unavailable = search.matches(query: "eta rill", players: players, journalPlayers: roster,
                                      inGame: [first.id], contacts: [])
    assert(unavailable.map(\.id) == [.player(first.id), .player(second.id), .player(selectedContact.id)])

    let unmatched = search.matches(query: "Saffron Bend", players: players, journalPlayers: roster,
                                   inGame: [], contacts: nil)
    assert(unmatched.isEmpty, "Wait for both sources before offering Create")
    let create = search.matches(query: " \t Saffron Bend  \n", players: players, journalPlayers: roster,
                                inGame: [], contacts: [])
    assert(create.map(\.id) == [.create])
    assert(search.player(for: create[0], in: players).name == "Saffron Bend")
    let onlyInGame = search.matches(query: "Fern Thicket", players: players, journalPlayers: roster,
                                    inGame: [fourth.id], contacts: [])
    assert(onlyInGame.map(\.id) == [.player(fourth.id)] && onlyInGame.first?.isInGame == true)
    let partialInGame = search.matches(query: " Fern ", players: players, journalPlayers: roster,
                                       inGame: [fourth.id], contacts: [])
    assert(partialInGame.map(\.id) == [.player(fourth.id), .create])
    assert(partialInGame.map(\.isInGame) == [true, false])
    let newPlayer = search.player(for: partialInGame[1], in: players)
    assert(newPlayer.name == "Fern" && newPlayer.id != fourth.id)
}

testPlayerSearch()
print("PASS: player suggestions, localized search, duplicate names, Contacts identity, pending results, and Create with partial matches")

func testPlayerSearchResultLimit() {
    let roster = (1...7).map { Player(name: "Aster Player \($0)") }
    let contacts = (1...4).map { PlayerSearch.Contact(id: "aster-\($0)", name: "Aster Contact \($0)") }
    let search = PlayerSearch()
    let loading = search.matches(query: "aster", players: roster, journalPlayers: roster,
                                 inGame: [], contacts: nil)
    assert(loading.map(\.id) == roster.prefix(5).map { .player($0.id) })

    let mixedRoster = Array(roster.prefix(3))
    let mixed = search.matches(query: "aster", players: mixedRoster, journalPlayers: mixedRoster,
                               inGame: [], contacts: contacts)
    assert(mixed.map(\.id) == mixedRoster.map { .player($0.id) } + [.contact(contacts[0].id), .create],
           "Player, Contacts, and Create rows share the five-result limit")

    let exactContact = PlayerSearch.Contact(id: "aster-exact", name: "Aster")
    let exact = search.matches(query: "aster", players: roster, journalPlayers: roster,
                               inGame: [], contacts: contacts + [exactContact])
    assert(exact.map(\.id) == [.contact(exactContact.id)] + roster.prefix(4).map { .player($0.id) },
           "An exact name stays visible when partial matches fill the list")
}

func testPlayerSearchSharedIdentity() {
    let player = Player(name: "Mára Vale")
    let roster = [player]
    let contact = PlayerSearch.Contact(id: "mara-contact", name: " MARA VALE ")
    var search = PlayerSearch()
    let recent = search.matches(query: "", players: roster, journalPlayers: roster, inGame: [], contacts: nil)
    assert(recent.map(\.id) == [.player(player.id)])
    let pickedRecent = search.player(for: recent[0], in: roster)
    let seatedFromRecent = search.matches(query: "mara vale", players: roster, journalPlayers: roster,
                                          inGame: [pickedRecent.id], contacts: [contact])
    let sharedIDs: [PlayerSearch.Match.ID] = [.player(player.id), .contact(contact.id)]
    assert(seatedFromRecent.map(\.id) == sharedIDs && seatedFromRecent.map(\.isInGame) == [true, true],
           "Adding a recent player disables their matching Contacts result")

    let available = search.matches(query: "mara vale", players: roster, journalPlayers: roster,
                                   inGame: [], contacts: [contact])
    assert(available.map(\.id) == sharedIDs && available.map(\.isInGame) == [false, false])
    let pickedContact = search.player(for: available[1], in: roster)
    assert(pickedContact.id == player.id, "Adding from Contacts reuses the existing journal player")
    let seatedFromContact = search.matches(query: "mara vale", players: roster, journalPlayers: roster,
                                           inGame: [pickedContact.id], contacts: [contact])
    assert(seatedFromContact.map(\.id) == sharedIDs && seatedFromContact.map(\.isInGame) == [true, true])

    let namesake = PlayerSearch.Contact(id: "different-contact", name: contact.name)
    let ambiguous = PlayerSearch().matches(query: "mara vale", players: roster, journalPlayers: roster,
                                           inGame: [player.id], contacts: [contact, namesake])
    assert(ambiguous.map(\.isInGame) == [true, false, false],
           "Two Contacts cards with the same name need independent identities")
}

testPlayerSearchResultLimit()
testPlayerSearchSharedIdentity()
print("PASS: five search rows, exact matches, and shared player identity across recent players and Contacts")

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
var filtered = SessionFilters(gameTitle: "PINE  circuit")
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [
    winAfter, winOnThrough, otherPlayer, noWinner, lost, absent, sharedOnFrom, winBefore
])
filtered.outcome = .wins
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [
    winAfter, winOnThrough, otherPlayer, sharedOnFrom, winBefore
])
filtered.playerID = friend.id
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winAfter, winOnThrough, sharedOnFrom, winBefore])
filtered.playDate = .preset(.lastWeek)
assert(filtered.sessions(in: filterJournal, calendar: playCalendar, now: playDate(8, 12)) == [
    winOnThrough, sharedOnFrom, winBefore
])
filtered.playDate = .range(playDate(7, 12)...playDate(8, 12))
assert(filtered.count == 4)
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, sharedOnFrom])

filtered.outcome = .losses
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [lost])
filtered.outcome = nil
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, noWinner, lost, absent, sharedOnFrom])
filtered.playDate = .range(playDate(8, 12)...playDate(8, 12))
assert(filtered.sessions(in: filterJournal, calendar: playCalendar) == [winOnThrough, noWinner, lost, absent])

let noMarkedCurrentPlayer = JournalData(players: [friend], sessions: [absent])
assert(SessionFilters(outcome: .wins).sessions(in: noMarkedCurrentPlayer, calendar: playCalendar).isEmpty)
assert(SessionFilters(outcome: .losses).sessions(in: noMarkedCurrentPlayer, calendar: playCalendar).isEmpty)
assert(SessionFilters().sessions(in: noMarkedCurrentPlayer, calendar: playCalendar) == [absent])
print("PASS: combined filters, normalized choices, player identity, shared wins, losses, undecided and absent outcomes, and inclusive local dates across daylight saving")

func date(in calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

func testSessionDatePresets() {
    let now = date(in: playCalendar, 2024, 3, 11, hour: 12)
    let today = GameSession(date: date(in: playCalendar, 2024, 3, 11, hour: 23, minute: 59))
    let tomorrow = GameSession(date: date(in: playCalendar, 2024, 3, 12))
    let firstDays: [(SessionDatePreset, Date)] = [
        (.lastWeek, date(in: playCalendar, 2024, 3, 5)),
        (.lastMonth, date(in: playCalendar, 2024, 2, 12)),
        (.lastYear, date(in: playCalendar, 2023, 3, 12))
    ]

    for (preset, firstDay) in firstDays {
        let first = GameSession(date: firstDay)
        let before = GameSession(date: firstDay.addingTimeInterval(-1))
        let journal = JournalData(sessions: [first, before, tomorrow, today])
        let filters = SessionFilters(playDate: .preset(preset))
        assert(filters.count == 1)
        assert(filters.sessions(in: journal, calendar: playCalendar, now: now) == [today, first],
               "\(preset) includes both boundary days and excludes their neighbors")
    }

    let monthEnd = date(in: playCalendar, 2024, 3, 31)
    let leapDay = date(in: playCalendar, 2024, 2, 29)
    assert(SessionDatePreset.lastMonth.dates(through: monthEnd, calendar: playCalendar).lowerBound
           == date(in: playCalendar, 2024, 3, 1))
    assert(SessionDatePreset.lastYear.dates(through: leapDay, calendar: playCalendar).lowerBound
           == date(in: playCalendar, 2023, 3, 1))
}

testSessionDatePresets()
print("PASS: rolling date presets, inclusive local boundaries, daylight saving, month end, and leap year")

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
func play(_ title: String, on date: Date, with companion: Player, winner: Player? = nil) -> GameSession {
    GameSession(game: title, date: date, entries: [Entry(playerID: me.id, isWinner: winner?.id == me.id),
                                                   Entry(playerID: companion.id, isWinner: winner?.id == companion.id)])
}

let firstDay = localDate(2, 8)
let nextDay = localDate(3, 10)
let now = localDate(3, 9, hour: 12)
let outsideWindow = [
    play("Lantern Crossing", on: firstDay.addingTimeInterval(-1), with: friend, winner: friend),
    play("Old Orchard", on: firstDay.addingTimeInterval(-1), with: other, winner: other),
    play("Tomorrow's Trail", on: nextDay, with: other, winner: other)
]
let windowPlays = [
    play(" lantern\t crossing ", on: firstDay, with: friend, winner: me),
    play("Lantern Crossing", on: nextDay.addingTimeInterval(-1), with: friend, winner: friend),
    play("Stone Garden", on: localDate(3, 5), with: secondFriend),
    GameSession(game: "Paper Fox", date: now, entries: [Entry(playerID: other.id, isWinner: true)])
]
let summary = HistorySummary(playerID: me.id, sessions: windowPlays + outsideWindow, now: now, calendar: calendar)
assert(summary.start == firstDay && summary.today == localDate(3, 9))
assert(summary.window == firstDay..<nextDay)
assert(summary.stats.played == 3 && summary.companionCount == 2)
assert(summary.stats.decided == 2 && summary.stats.rate == "50%")
let emptySummary = HistorySummary(playerID: me.id, sessions: outsideWindow, now: now, calendar: calendar)
assert(emptySummary.stats.played == 0 && emptySummary.companionCount == 0 && emptySummary.stats.rate == "—")
let recentJournal = JournalData(players: [me, friend, secondFriend, other], sessions: outsideWindow + windowPlays)
let recentSessions = recentJournal.sessions(in: summary.window)
assert(recentSessions == windowPlays && recentJournal.sessions(in: nil) == recentJournal.sessions)
assert(GameTitleGroup.all(in: recentSessions, playerID: me.id).map(\.title) == ["Lantern Crossing", "Paper Fox", "Stone Garden"])
let crossing = GameTitleGroup.find("lantern crossing", in: recentSessions, playerID: me.id)
assert(crossing?.sessions == [windowPlays[1], windowPlays[0]] && crossing?.stats.rate == "50%")
assert(PlayerStats.companionSessionCounts(me.id, sessions: recentSessions) == [friend.id: 2, secondFriend.id: 1])
print("PASS: History's inclusive 29-day boundary and exclusive tomorrow across daylight saving, scoped title history and win rate, shared companion counts, and empty window")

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
let coWinnerSummary = "The Moonlit Gardens of Brackenridge. Me. 1st. Co-winner. Alex. 48. Co-winner. Sorrel Lane. 123456789. Mika Flint. No score."
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: false) ==
       "\(coWinnerSummary) Session photo excluded")
assert(recapContent(recapSession).accessibilitySummary(includesPhoto: true) ==
       "\(coWinnerSummary) Session photo included")
print("PASS: recap reports blank and long scores, zero, one or multiple winners, and photo opt-in")

private func bgdbReply(to request: URLRequest, status: Int = 200, headers: [String: String] = [:],
                       body: String = #"{"suggestions":[]}"#) -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
}

@MainActor private func testBGDBRequestsAndCache() async {
    var requests: [URLRequest] = []
    var waits: [Duration] = []
    var time = Date(timeIntervalSince1970: 100)
    let fixture = """
    {"suggestions":[{"name":"Wingspan"},{"name":"Wingspan: European Expansion"},
    {"name":"Wingspan"},{"name":"Wingspan Asia"},{"name":"Finspan"},{"name":"Wyrmspan"}]}
    """
    let search = BGDBAutocomplete(load: { request in
        requests.append(request)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        if query == "No match" { return bgdbReply(to: request, headers: ["Cache-Control": "max-age=30, no-store"]) }
        return bgdbReply(to: request, headers: ["Cache-Control": "max-age=10", "Age": "2"], body: fixture)
    }, now: { time }, wait: { waits.append($0) })

    assert(search.updateTitle(" W ") == nil)
    let obsolete = search.updateTitle("Win")
    await search.updateTitle("  Mü + & More # \n")?.value
    await obsolete?.value
    assert(waits == [.milliseconds(350)] && requests.count == 1, "Only the final title reaches the transport")
    let request = requests[0]
    let url = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
    assert(url.scheme == "https" && url.host == "api.theboardgamedb.com" && url.path == "/v1/suggest")
    assert(url.queryItems == [URLQueryItem(name: "q", value: "Mü + & More #")])
    assert(url.percentEncodedQuery?.contains("%2B") == true, "A literal plus survives form decoding")
    assert(request.httpMethod == "GET" && request.timeoutInterval == 5)
    assert(request.value(forHTTPHeaderField: "Authorization") == nil && request.value(forHTTPHeaderField: "Cookie") == nil)
    let expected = ["Wingspan", "Wingspan: European Expansion", "Wingspan", "Wingspan Asia", "Finspan"]
    if case let .results(names, elapsed?) = search.state {
        assert(names == expected && elapsed >= .zero, "Retain provider rank, including ambiguous editions")
    } else {
        assertionFailure("Expected a timed response")
    }
    assert(search.useTitle(expected[1]) == expected[1] && search.state == .idle)
    assert(search.updateTitle("Mü + & More #") == nil)
    assert(search.state == .results(expected, elapsed: nil) && requests.count == 1)
    time = time.addingTimeInterval(8)
    await search.updateTitle("Mü + & More #")?.value
    assert(requests.count == 2, "HTTP Age counts against cache freshness")

    await search.updateTitle("No match")?.value
    if case .results([], elapsed: .some) = search.state {} else { assertionFailure("Expected an empty result") }
    assert(search.useTitle() == "No match")
    await search.updateTitle("No match")?.value
    assert(requests.count == 4, "No-store responses are fetched again")
}

@MainActor private func testBGDBStaleResponse() async {
    var delayed: CheckedContinuation<(Data, URLResponse), Never>?
    var delayedRequest: URLRequest?
    let search = BGDBAutocomplete(load: { request in
        if request.url?.query == "q=Old" {
            delayedRequest = request
            return await withCheckedContinuation { delayed = $0 }
        }
        return bgdbReply(to: request, body: #"{"suggestions":["New title"]}"#)
    }, wait: { _ in })

    let old = search.updateTitle("Old")
    for _ in 0..<100 where delayed == nil { await Task.yield() }
    guard let delayed, let delayedRequest else { preconditionFailure("The first request did not start") }
    await search.updateTitle("New")?.value
    delayed.resume(returning: bgdbReply(to: delayedRequest, body: #"{"suggestions":["Old title"]}"#))
    await old?.value
    if case .results(["New title"], elapsed: .some) = search.state {} else {
        assertionFailure("A transport that ignores cancellation must not overwrite the latest suggestions")
    }
}

private final class BGDBConsentDefaults: UserDefaults {
    override func string(forKey defaultName: String) -> String? { nil }
    override func set(_ value: Any?, forKey defaultName: String) {}
}

@MainActor private final class BGDBDiagnosticRecorder: AnalyticsSink {
    var failures: [BGDBAutocompleteFailure] = []
    func capture(_ event: ProductEvent) {}
    func captureWriteFailure(_ operation: JournalWriteOperation) {}
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {}
    func captureBGDBAutocompleteFailure(_ failure: BGDBAutocompleteFailure) { failures.append(failure) }
    func stopAndDiscard() {}
}

@MainActor private func testBGDBFailureReporting() async {
    let recorder = BGDBDiagnosticRecorder()
    let consent = AnalyticsConsent(defaults: BGDBConsentDefaults()) { recorder }
    var time = Date(timeIntervalSince1970: 100)
    var requests = 0
    let search = BGDBAutocomplete(load: { request in
        requests += 1
        switch request.url?.query {
        case "q=offline": throw URLError(.notConnectedToInternet)
        case "q=timeout": throw URLError(.timedOut)
        case "q=cancelled": throw URLError(.cancelled)
        case "q=server": return bgdbReply(to: request, status: 503, body: "Synthetic server text")
        case "q=bad": return bgdbReply(to: request, body: #"{"other":"Synthetic private response"}"#)
        case "q=limited": return bgdbReply(to: request, status: 429, headers: ["Retry-After": "7"])
        case "q=date": return bgdbReply(to: request, status: 429, headers: ["Retry-After": "Thu, 01 Jan 1970 00:05:00 GMT"])
        case "q=missing": return bgdbReply(to: request, status: 429)
        default: return bgdbReply(to: request, status: 204, body: "")
        }
    }, analytics: ProductAnalytics(consent: consent), now: { time }, wait: { _ in })

    await search.updateTitle("offline")?.value
    assert(recorder.failures.isEmpty, "The transport error cannot bypass consent")
    consent.setSharing(true)
    await search.updateTitle("timeout")?.value
    assert(search.useTitle() == "timeout", "A timeout leaves the typed name usable")
    await search.updateTitle("offline")?.value
    assert(recorder.failures == [.init(category: .transport)], "Offline and timeout share a diagnostic cooldown")
    time = time.addingTimeInterval(60)
    await search.updateTitle("offline")?.value
    await search.updateTitle("server")?.value
    await search.updateTitle("bad")?.value
    await search.updateTitle("cancelled")?.value
    assert(search.state == .idle)
    await search.updateTitle("empty")?.value
    assert(recorder.failures == [.init(category: .transport), .init(category: .transport),
                                 .init(category: .http, httpStatus: 503), .init(category: .decoding, httpStatus: 200)])

    await search.updateTitle("limited")?.value
    let until = time.addingTimeInterval(7)
    if case .failed(.rateLimited, _, until) = search.state {} else { assertionFailure("429 should expose a retry date") }
    let requestCount = requests
    time = time.addingTimeInterval(6)
    assert(search.updateTitle("Other game name") == nil && search.state == .coolingDown(until: until))
    assert(search.useTitle() == "Other game name" && requests == requestCount && recorder.failures.count == 5)

    let properties = recorder.failures[4].properties
    assert(properties as NSDictionary == ["provider": "bgdb", "endpoint": "suggest_games",
                                          "error_category": "rate_limited", "http_status": 429] as NSDictionary)
    assert(Set(recorder.failures[0].properties.keys) == ["provider", "endpoint", "error_category"])
    var extraProperties = properties
    extraProperties["query"] = "Synthetic search phrase"
    extraProperties["response"] = "Synthetic server text"
    extraProperties["url"] = "Synthetic full URL"
    extraProperties["distinct_id"] = "Synthetic identifier"
    assert(BGDBAutocompleteFailure.approvedProperties(from: extraProperties) as NSDictionary == properties as NSDictionary)

    time = until
    await search.updateTitle("date")?.value
    let httpDate = Date(timeIntervalSince1970: 300)
    assert(search.updateTitle("limited") == nil && search.state == .coolingDown(until: httpDate))
    assert(recorder.failures.last == .init(category: .rateLimited, httpStatus: 429) && recorder.failures.count == 6)
    time = httpDate
    consent.setSharing(false)
    await search.updateTitle("missing")?.value
    assert(search.updateTitle("server") == nil && search.state == .coolingDown(until: time.addingTimeInterval(60)))
    assert(recorder.failures.count == 6, "Withdrawal prevents further diagnostics")
}

await testBGDBRequestsAndCache()
await testBGDBStaleResponse()
await testBGDBFailureReporting()
print("PASS: keyless BGDB request, debounce, stale and cancelled lookups, top-five order, cache freshness, free text, Retry-After, and consent-gated sanitized diagnostics")
