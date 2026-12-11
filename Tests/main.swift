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

let replay = breakdown.playAgainDraft()
assert(replay.scoreFormat == .single && replay.scoreCategories.isEmpty, "Replay starts with the default scoring format")
assert(replay.entries.map(\.playerID) == breakdown.entries.map(\.playerID), "Replay keeps the players")
assert(replay.entries.allSatisfy { $0.score.isEmpty && $0.subtotals.isEmpty && !$0.isWinner }, "Replay clears both kinds of scores and the winner")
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
