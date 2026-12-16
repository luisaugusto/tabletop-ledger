import SwiftUI

private let secondaryInk = Color(red: 0.36, green: 0.34, blue: 0.30)

struct GamesPlayedView: View {
    @Environment(JournalStore.self) private var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var textSize
    var window: Range<Date>? = nil

    var body: some View {
        let shared = sharing?.confirmedPlays(calendar: calendar, in: window) ?? []
        let games = GameTitleGroup.all(in: store.data.sessions(in: window), playerID: store.me.id, shared: shared)
        Group {
            if games.isEmpty {
                let canConfirm = sharing?.received.contains { $0.recap.proposal != nil } == true
                ContentUnavailableView("No games yet", systemImage: "dice",
                                       description: Text(canConfirm
                                           ? "Log a session or confirm you played in a shared session."
                                           : "Games appear here after you log a session."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(games.count == 1 ? "1 title" : "\(games.count) titles")
                            Spacer()
                            if !textSize.isAccessibilitySize {
                                Text("Win rate").padding(.trailing, 35)
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(secondaryInk)
                        .padding(.leading, 4)
                        LazyVStack(spacing: 0) {
                            ForEach(games) { game in
                                if game.id != games.first?.id {
                                    Divider().padding(.horizontal, 16)
                                }
                                row(game)
                            }
                        }
                        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
                        .overlay {
                            RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.ink.opacity(0.08))
                                .allowsHitTesting(false)
                        }
                        Text("Win rates use sessions with a recorded winner.")
                            .font(.footnote)
                            .foregroundStyle(secondaryInk)
                            .padding(.horizontal, 4)
                            .padding(.top, 3)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 22)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cream)
        .navigationTitle("Games Played")
        .navigationBarTitleDisplayMode(.inline)
        .historyStatsSubtitle(for: window)
    }

    private func row(_ game: GameTitleGroup) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))

        return NavigationLink(value: SessionRoute.gameHistory(game.id, window: window)) {
            HStack(spacing: 11) {
                layout {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(game.title).font(.headline).foregroundStyle(Theme.forest)
                        Text(game.sessionCount).font(.subheadline).foregroundStyle(secondaryInk)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        if textSize.isAccessibilitySize {
                            Text("Win rate").font(.subheadline).foregroundStyle(secondaryInk)
                        }
                        Text(game.stats.rate).font(.headline).monospacedDigit()
                            .foregroundStyle(game.stats.decided == 0 ? secondaryInk : Theme.forest)
                            .fixedSize()
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryInk)
                    .frame(width: 10)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(game.title)
        .accessibilityValue("\(game.sessionCount), \(game.accessibleRate)")
        .accessibilityIdentifier("game.\(game.id)")
    }
}

struct GameHistoryView: View {
    @Environment(JournalStore.self) private var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var textSize
    let gameKey: String
    var window: Range<Date>? = nil

    var body: some View {
        let shared = sharing?.confirmedPlays(calendar: calendar, in: window) ?? []
        let game = GameTitleGroup.find(gameKey, in: store.data.sessions(in: window), playerID: store.me.id, shared: shared)
        Group {
            if let game {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        Text("\(game.sessionCount) · \(game.stats.rate) win rate")
                            .font(.subheadline)
                            .foregroundStyle(secondaryInk)
                            .accessibilityLabel("\(game.sessionCount), \(game.accessibleRate)")
                        ForEach(history(for: game)) { session in
                            row(session)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            } else {
                ContentUnavailableView("No sessions for this game", systemImage: "calendar",
                                       description: Text("Sessions with this title will appear here."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cream)
        .navigationTitle(game?.title ?? "Session History")
        .navigationBarTitleDisplayMode(.inline)
        .historyStatsSubtitle(for: window)
    }

    private struct HistoryRow: Identifiable {
        let id: String
        let route: SessionRoute
        let date: Date
        let count: Int
        let outcome: (label: String, isWin: Bool)
    }

    private func history(for game: GameTitleGroup) -> [HistoryRow] {
        let logged = game.sessions.map {
            HistoryRow(id: $0.id.uuidString, route: .session($0.id, keepsNavigationAfterEdit: true),
                       date: $0.date, count: $0.entries.count, outcome: outcome(for: $0))
        }
        let shared = game.shared.map { play in
            HistoryRow(id: "shared-\(play.id)", route: .sharedSession(play.id),
                       date: play.date, count: play.playerCount, outcome: (play.resultLabel, play.won))
        }
        return (logged + shared).sorted { $0.date > $1.date }
    }

    private func row(_ session: HistoryRow) -> some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        let date = session.date.formatted(.dateTime.month(.abbreviated).day().year())
        let count = session.count
        let playerCount = count == 1 ? "1 player" : "\(count) players"
        let outcome = session.outcome
        let detail: String
        if case .sharedSession = session.route { detail = "\(playerCount) · Shared" } else { detail = playerCount }

        return NavigationLink(value: session.route) {
            HStack(spacing: 11) {
                layout {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(date).font(.headline).foregroundStyle(Theme.forest)
                        Text(detail).font(.subheadline).foregroundStyle(secondaryInk)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(outcome.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(outcome.isWin ? Theme.forest : secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryInk)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(minHeight: 62)
            .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.ink.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date)
        .accessibilityValue("\(detail), \(outcome.label)")
        .accessibilityIdentifier("game-session")
    }

    private func outcome(for session: GameSession) -> (label: String, isWin: Bool) {
        let winners = session.entries.filter(\.isWinner)
        let me = store.me.id
        guard !winners.isEmpty else { return ("No winner recorded", false) }
        guard session.entries.contains(where: { $0.playerID == me }) else { return ("Winner recorded", false) }
        guard winners.contains(where: { $0.playerID == me }) else { return ("Loss", false) }
        return (winners.count == 1 ? "Win" : "Shared win", true)
    }
}

private extension GameTitleGroup {
    var sessionCount: String {
        let count = sessions.count + shared.count
        return count == 1 ? "1 session" : "\(count) sessions"
    }
    var accessibleRate: String { stats.decided == 0 ? "No decided sessions" : "\(stats.rate) win rate" }
}
