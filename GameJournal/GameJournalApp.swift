import CloudKit
import SwiftUI

private struct OpenSavedSessionKey: EnvironmentKey {
    static let defaultValue: (UUID) -> Void = { _ in }
}

private extension EnvironmentValues {
    var openSavedSession: (UUID) -> Void {
        get { self[OpenSavedSessionKey.self] }
        set { self[OpenSavedSessionKey.self] = newValue }
    }
}

@main struct GameJournalApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: JournalStore
    @State private var sync: JournalSync

    init() {
        #if DEBUG
        if let store = UITestJournal.open() {
            _store = State(initialValue: store)
            #if targetEnvironment(simulator)
            let cloud = SimulatorJournalCloud()
            #else
            let cloud = CloudKitJournal(containerID: nil)
            #endif
            _sync = State(initialValue: JournalSync(store: store, cloud: cloud))
            return
        }
        #endif
        let store = JournalStore()
        #if targetEnvironment(simulator)
        let containerID: String? = nil
        #else
        let containerID = Bundle.main.object(forInfoDictionaryKey: "JournalCloudContainer") as? String
        #endif
        _store = State(initialValue: store)
        _sync = State(initialValue: JournalSync(store: store, cloud: CloudKitJournal(containerID: containerID)))
    }

    var body: some Scene {
        WindowGroup {
            LaunchExperience {
                JournalTabs(sync: sync)
            }
            .environment(store).tint(Theme.forest).preferredColorScheme(.light)
            .alert("Journal unavailable", isPresented: Binding(get: { store.error != nil }, set: { _ in })) { Button("OK") {} } message: { Text(store.error ?? "") }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await sync.refresh()
                    do { try await Task.sleep(for: .seconds(30)) }
                    catch { return }
                }
            }
            .task(id: store.localRevision) {
                if store.syncEnabled { await sync.refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                Task { await sync.accountChanged() }
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor private final class SimulatorJournalCloud: JournalCloud {
    private var records: [JournalRecordKey: JournalChange] = [:]

    func currentAccount() async throws -> String? { "synthetic-simulator-account" }
    func versions(account: String) async throws -> [JournalRecordKey: JournalVersion] { records.mapValues(\.version) }
    func read(_ key: JournalRecordKey, account: String) async throws -> JournalChange {
        guard let record = records[key] else { throw JournalCloudError.conflict }
        return record
    }
    func write(_ change: JournalChange, replacing: JournalVersion?, account: String) async throws {
        guard records[change.key]?.version == replacing else { throw JournalCloudError.conflict }
        records[change.key] = change
    }
}
#endif

struct JournalTabs: View {
    private enum Tab: Hashable { case history, players, profile }

    @State private var selectedTab: Tab = .history
    @State private var historyPath: [HistoryView.Route] = []
    @State private var profileNavigationID: UUID?
    let sync: JournalSync

    var body: some View {
        TabView(selection: $selectedTab) {
            HistoryView(path: $historyPath) {
                profileNavigationID = UUID()
                selectedTab = .profile
            }
            .tabItem { Label("History", systemImage: "calendar") }
            .tag(Tab.history)
            PlayersView()
                .tabItem { Label("Players", systemImage: "person.2") }
                .tag(Tab.players)
            ProfileView(sync: sync, navigationID: profileNavigationID) { selectedTab = .players }
                .tabItem { Label("Me", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
        }
        .environment(\.openSavedSession) { sessionID in
            let savedPath: [HistoryView.Route] = [.session(sessionID)]
            if historyPath != savedPath {
                historyPath = savedPath
            }
            selectedTab = .history
        }
    }
}
struct HistoryView: View {
    enum Route: Hashable {
        case session(UUID)
        case allSessions
    }

    @Environment(JournalStore.self) private var store
    @Environment(\.calendar) private var calendar
    @Binding var path: [Route]
    let openMe: () -> Void
    @State private var editing: GameSession?
    @State private var savedSessionID: UUID?

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 0) {
                    GeometryReader { proxy in
                        let offset = proxy.frame(in: .named("journalScroll")).minY
                        let stretch = max(0, offset)
                        ForestHeader(stretch: stretch)
                            .frame(height: 165 + stretch)
                            .offset(y: offset > 0 ? -offset : -offset * 0.28)
                    }
                    .frame(height: 165)

                    VStack(alignment: .leading, spacing: 18) {
                        TimelineView(.everyMinute) { context in
                            let summary = HistorySummary(playerID: store.me.id, sessions: store.data.sessions,
                                                         now: context.date, calendar: calendar)
                            HistorySummaryCard(summary: summary, openMe: openMe)
                        }
                        recentSessions
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
                    .background(Theme.cream, in: Theme.sheetShape)
                    .padding(.top, -26)
                }
            }
            .coordinateSpace(name: "journalScroll")
            .scrollBounceBehavior(.always)
            .background(Theme.cream)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .session(let id): SessionDetail(sessionID: id)
                case .allSessions: AllSessionsView()
                }
            }
            .safeAreaInset(edge: .bottom) { logGame }
            .sheet(item: $editing, onDismiss: {
                guard let savedSessionID else { return }
                self.savedSessionID = nil
                path = [.session(savedSessionID)]
            }) { draft in
                NavigationStack {
                    SessionEditor(session: draft, players: store.data.players) { savedSessionID = $0 }
                }
            }
        }
    }

    private var recentSessions: some View {
        let sessions = store.data.sessionsNewestFirst().prefix(3)
        let count = store.data.sessions.count
        let footer: LocalizedStringKey = count == 1 ? "See all \(count) session" : "See all \(count) sessions"

        return VStack(alignment: .leading, spacing: 10) {
            Text("Recent sessions")
                .font(.title2.bold())
                .foregroundStyle(Theme.forest)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                if sessions.isEmpty {
                    Text("No sessions yet")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    rowSeparator
                }
                ForEach(sessions) { session in
                    NavigationLink(value: Route.session(session.id)) { sessionRow(session) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("history-session-\(session.id.uuidString)")
                    rowSeparator
                }
                NavigationLink(value: Route.allSessions) {
                    HStack(spacing: 8) {
                        Text(footer)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        recentChevron
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(.white.opacity(0.58), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Theme.ink.opacity(0.08))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func sessionRow(_ session: GameSession) -> some View {
        let count = session.entries.count
        let players: LocalizedStringKey = count == 1 ? "\(count) player" : "\(count) players"
        let date = session.date

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.game).font(.headline).foregroundStyle(Theme.forest)
                Text("\(date, format: .dateTime.month(.abbreviated).day()) · \(Text(players))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            recentChevron
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 61)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(session.game), \(date, format: .dateTime.month(.wide).day().year()), \(Text(players))"))
    }

    private var rowSeparator: some View {
        Rectangle().fill(Theme.ink.opacity(0.09))
            .frame(height: 1)
            .padding(.horizontal, 16)
            .accessibilityHidden(true)
    }

    private var recentChevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.forest.opacity(0.67))
            .accessibilityHidden(true)
    }

    private var logGame: some View {
        Button {
            editing = GameSession(entries: [Entry(playerID: store.me.id)])
        } label: {
            Label("Log game", systemImage: "plus")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(Theme.rust, in: RoundedRectangle(cornerRadius: 14))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .background(Theme.cream.opacity(0.96))
    }
}

private struct HistorySummaryCard: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    let summary: HistorySummary
    let openMe: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            metrics
        }
        .padding(20)
        .foregroundStyle(Theme.cream)
        .background(
            LinearGradient(colors: [Theme.forest, Color(red: 0.17, green: 0.33, blue: 0.24)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
    }

    private var heading: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        let rangeFormat = Date.IntervalFormatStyle(calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated).day()

        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text("Last 30 days")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(summary.start..<summary.today, format: rangeFormat)
                    .font(.caption)
                    .foregroundStyle(Theme.cream.opacity(0.82))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: openMe) {
                HStack(spacing: 6) {
                    Text("Full stats").fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Theme.cream.opacity(0.15), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var metrics: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))

        return layout {
            metric("Games played", value: summary.stats.played.formatted())
            metricSeparator
            metric("Played with", value: summary.companionCount.formatted())
            metricSeparator
            metric("Win rate", value: summary.stats.rate)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var metricSeparator: some View {
        if !typeSize.isAccessibilitySize {
            Rectangle().fill(Theme.cream.opacity(0.30))
                .frame(width: 1)
                .accessibilityHidden(true)
        }
    }

    private func metric(_ label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(value).font(.title2.bold().monospacedDigit())
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.cream.opacity(0.86))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value))
    }
}

struct AllSessionsView: View {
    @Environment(JournalStore.self) private var store
    private let initialFilter: SessionFilter?

    init(initialFilter: SessionFilter? = nil) {
        self.initialFilter = initialFilter
    }

    var body: some View {
        let journal = store.data
        let count = journal.sessions.count
        let countText: LocalizedStringKey = count == 1 ? "\(count) logged session" : "\(count) logged sessions"
        let sessions = journal.sessionsNewestFirst(matching: initialFilter)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(countText)
                        .foregroundStyle(.secondary)
                    if case .gameTitle(let title)? = initialFilter {
                        Text("Showing \(title)")
                            .foregroundStyle(Theme.forest)
                    }
                }
                .font(.subheadline)

                if sessions.isEmpty {
                    ContentUnavailableView(count == 0 ? "No sessions yet" : "No matching sessions", systemImage: "dice")
                        .frame(maxWidth: .infinity)
                }

                ForEach(sessions) { session in
                    NavigationLink(value: HistoryView.Route.session(session.id)) {
                        SessionCard(session: session)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .background(Theme.cream)
        .navigationTitle("All Sessions")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
    }
}
struct StatsCard: View {
    @Environment(JournalStore.self) var store
    var player: Player
    var onShowPlayers: (() -> Void)? = nil

    var body: some View {
        let stats = PlayerStats.calculate(player.id, sessions: store.data.sessions)
        let playedWith = PlayerStats.companionCount(player.id, sessions: store.data.sessions)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading) { Text(player.isMe ? "Your stats" : "\(player.name)’s stats").font(.headline); Text("All time").font(.caption).opacity(0.8) }
            HStack(spacing: 0) {
                metric("dice.fill", "\(stats.played)", "Games played")
                Rectangle().fill(Theme.cream.opacity(0.30)).frame(width: 1, height: 62)
                if let onShowPlayers {
                    Button(action: onShowPlayers) {
                        metric("person.2", "\(playedWith)", "Played with", showsChevron: true)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Played with")
                    .accessibilityValue("\(playedWith)")
                    .accessibilityHint("Opens the Players tab.")
                } else {
                    metric("person.2", "\(playedWith)", "Played with")
                }
                Rectangle().fill(Theme.cream.opacity(0.30)).frame(width: 1, height: 62)
                metric("trophy", stats.rate, "Win rate")
            }
        }.padding(20).foregroundStyle(Theme.cream).background(LinearGradient(colors: [Theme.forest, Theme.forest.opacity(0.9)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22))
    }

    private func metric(_ icon: String, _ value: String, _ label: String, showsChevron: Bool = false) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(Color(red: 0.91, green: 0.80, blue: 0.53))
            Text(value).font(.title2.bold())
            HStack(spacing: 4) {
                Text(label).lineLimit(1).minimumScaleFactor(0.8)
                if showsChevron {
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }
}
struct SessionCard: View {
    @Environment(JournalStore.self) var store
    var session: GameSession
    var body: some View {
        HStack(spacing: 13) {
            PhotoTile(data: session.photo).frame(width: 82, height: 100).clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                Text(session.game).font(.headline).foregroundStyle(Theme.forest)
                Text(session.date, format: .dateTime.month(.abbreviated).day().year()).font(.caption).foregroundStyle(.secondary)
                Label("\(session.entries.count) players", systemImage: "person.2").font(.caption)
                if session.rating > 0 { Stars(rating: session.rating).font(.caption) }
                let winners = session.entries.filter(\.isWinner)
                if !winners.isEmpty { Label(winners.map { store.name($0.playerID) }.joined(separator: ", "), systemImage: "trophy.fill").font(.caption2.bold()).foregroundStyle(Theme.forest).lineLimit(2) }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }.padding(12).background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 20)).overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.ink.opacity(0.07))).shadow(color: Theme.ink.opacity(0.06), radius: 3, y: 2)
    }
}
struct SessionDetail: View {
    private enum Sheet: Identifiable {
        case replay(GameSession)
        case recap(SessionRecap)

        var id: UUID {
            switch self {
            case .replay(let draft): draft.id
            case .recap(let recap): recap.id
            }
        }
    }

    @Environment(JournalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSavedSession) private var openSavedSession
    @State private var confirmingDeletion = false
    @State private var deletionError: String?
    @State private var sheet: Sheet?
    @State private var showingEditor = false
    @State private var savedSessionID: UUID?
    let sessionID: UUID
    private var session: GameSession? { store.data.sessions.first { $0.id == sessionID } }
    var body: some View {
        Group {
            if let session {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if let photo = session.photo {
                            PhotoTile(data: photo).frame(height: 230).clipShape(RoundedRectangle(cornerRadius: 22))
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            Text(session.game).font(.system(.largeTitle, design: .serif).bold()).foregroundStyle(Theme.forest)
                            Label(session.date.formatted(date: .long, time: .omitted), systemImage: "calendar").font(.subheadline).foregroundStyle(.secondary)
                            Label("\(session.entries.count) players", systemImage: "person.2").font(.subheadline).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Players & scores").font(.headline)
                            ForEach(session.entries) { entry in
                                let finalScore = session.finalScore(for: entry)
                                HStack(spacing: 12) {
                                    Image(systemName: entry.isWinner ? "trophy.fill" : "person.crop.circle")
                                        .foregroundStyle(entry.isWinner ? Theme.gold : Theme.forest.opacity(0.6))
                                        .frame(width: 26)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(store.name(entry.playerID)).font(.body.weight(.medium))
                                        if entry.isWinner { Text("Winner").font(.caption).foregroundStyle(Theme.gold) }
                                    }
                                    Spacer()
                                    Text(finalScore ?? String(localized: "No score"))
                                        .font(finalScore == nil ? .caption : .title3.weight(.semibold))
                                        .foregroundStyle(finalScore == nil ? .secondary : Theme.ink)
                                }
                                if entry.id != session.entries.last?.id { Divider() }
                            }
                            if !session.entries.contains(where: \.isWinner) {
                                Text("No winner recorded").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(18).background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Session enjoyment").font(.headline)
                            if session.rating > 0 { Stars(rating: session.rating).font(.title3) }
                            else { Text("Not rated").foregroundStyle(.secondary) }
                        }
                        VStack(alignment: .leading, spacing: 9) {
                            Text("Notes").font(.headline)
                            Text(session.notes.isEmpty ? "No notes for this session." : session.notes)
                                .foregroundStyle(session.notes.isEmpty ? .secondary : Theme.ink)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(22)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Play Again", systemImage: "arrow.clockwise") {
                                sheet = .replay(session.playAgainDraft())
                            }
                            .accessibilityHint("Opens a new session with the same game and players")

                            Button("Share recap", systemImage: "square.and.arrow.up") {
                                sheet = .recap(SessionRecap(session: session, store: store))
                            }

                            Button("Edit", systemImage: "pencil") {
                                showingEditor = true
                            }

                            Divider()
                            Button("Delete session", systemImage: "trash", role: .destructive) {
                                confirmingDeletion = true
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("Session actions")
                        .accessibilityIdentifier("session-actions")
                    }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
            }
        }.background(Theme.cream).navigationTitle("Session").navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .alert("Delete this session?", isPresented: $confirmingDeletion) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    do { try store.deleteSession(sessionID); dismiss() }
                    catch { deletionError = error.localizedDescription }
                }
            } message: {
                Text("This removes the session and its attached photo from your journal.")
            }
            .alert("Couldn’t delete session", isPresented: Binding(get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
                Button("OK") { deletionError = nil }
            } message: { Text(deletionError ?? "") }
            .navigationDestination(isPresented: $showingEditor) {
                if let session {
                    SessionEditor(session: session, players: store.data.players) { savedSessionID = $0 }
                }
            }
            .onChange(of: showingEditor) { _, isPresented in
                if !isPresented { openSavedDetail() }
            }
            .sheet(item: $sheet, onDismiss: openSavedDetail) { sheet in
                switch sheet {
                case .replay(let draft):
                    NavigationStack {
                        SessionEditor(session: draft, players: store.data.players) { savedSessionID = $0 }
                    }
                case .recap(let recap):
                    SessionRecapSheet(recap: recap)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
            }
    }

    private func openSavedDetail() {
        guard let savedSessionID else { return }
        self.savedSessionID = nil
        openSavedSession(savedSessionID)
    }
}
struct PlayersView: View {
    @Environment(JournalStore.self) var store
    var body: some View {
        NavigationStack {
            List(store.data.players.filter { !$0.isMe }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) { player in
                NavigationLink(value: player) {
                    HStack { Image(systemName: "person.crop.circle.fill").font(.largeTitle).foregroundStyle(Theme.forest); VStack(alignment: .leading) { Text(player.name).font(.headline); Text("\(PlayerStats.calculate(player.id, sessions: store.data.sessions).played) games together").font(.caption).foregroundStyle(.secondary) } }
                }.listRowBackground(Color.white.opacity(0.55))
            }.scrollContentBackground(.hidden).background(Theme.cream).navigationTitle("Players")
                .overlay { if store.data.players.count <= 1 { ContentUnavailableView("Your gaming circle", systemImage: "person.2", description: Text("Add players while logging a session. They’ll appear here automatically.")) } }
                .navigationDestination(for: Player.self) { PlayerDetail(player: $0) }
                .navigationDestination(for: UUID.self) { SessionDetail(sessionID: $0) }
        }
    }
}
struct PlayerDetail: View {
    @Environment(JournalStore.self) var store
    @Environment(\.dismiss) private var dismiss
    var player: Player
    var sync: JournalSync? = nil
    var onShowPlayers: (() -> Void)? = nil
    var showsTotalSessionCount = false
    @State private var confirmingDeletion = false
    @State private var deletionError: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StatsCard(player: player, onShowPlayers: onShowPlayers)
                Text("Win rates include sessions with a recorded winner. Ties and team wins count as wins for each selected winner.").font(.caption).foregroundStyle(.secondary)
                if let sync { SyncSettingsLink(sync: sync) }
                if !player.isMe {
                    let shared = store.data.sessions.filter { s in s.entries.contains { $0.playerID == player.id } && s.entries.contains { $0.playerID == store.me.id } }
                    let myWins = shared.filter { s in s.entries.contains { $0.playerID == store.me.id && $0.isWinner } && !s.entries.contains { $0.playerID == player.id && $0.isWinner } }.count
                    let theirWins = shared.filter { s in s.entries.contains { $0.playerID == player.id && $0.isWinner } && !s.entries.contains { $0.playerID == store.me.id && $0.isWinner } }.count
                    Text("Head-to-head").font(.headline)
                    Text("You won \(myWins) · \(player.name) won \(theirWins)").font(.subheadline)
                    Text(myWins + theirWins == 0 ? "No head-to-head results yet" : "Your head-to-head win rate: \(Int((Double(myWins) / Double(myWins + theirWins) * 100).rounded()))%") .font(.subheadline.bold())
                    Text("Shared wins and sessions without a winner are excluded. Team membership is not tracked in v1.").font(.caption).foregroundStyle(.secondary)
                }
                SessionHistoryHeading(totalCount: showsTotalSessionCount ? store.data.sessions.count : nil)
                ForEach(store.data.sessions.filter { $0.entries.contains { $0.playerID == player.id } }.sorted { $0.date > $1.date }) { session in
                    NavigationLink(value: session.id) { SessionCard(session: session) }
                        .buttonStyle(.plain)
                }
            }.padding(20)
        }.background(Theme.cream).navigationTitle(player.name)
            .toolbar {
                if !player.isMe {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Delete player", systemImage: "trash", role: .destructive) { confirmingDeletion = true }
                    }
                }
            }
            .alert("Delete this player?", isPresented: $confirmingDeletion) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    do { try store.deletePlayer(player.id); dismiss() }
                    catch { deletionError = error.localizedDescription }
                }
            } message: {
                Text("Their sessions and scores stay in your journal. They’ll appear as Unknown player in those sessions.")
            }
            .alert("Couldn’t delete player", isPresented: Binding(get: { deletionError != nil }, set: { if !$0 { deletionError = nil } })) {
                Button("OK") { deletionError = nil }
            } message: { Text(deletionError ?? "") }
    }
}
struct SessionHistoryHeading: View {
    let totalCount: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Session history").font(.title2.bold())
            if let count = totalCount, let countLabel = SessionHistoryCount.accessibilityLabel(for: count) {
                let countText: LocalizedStringKey = count == 1 ? "\(count) session" : "\(count) sessions"
                Text(countText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text(verbatim: countLabel))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("session-history-heading")
    }
}
struct ProfileView: View {
    @Environment(JournalStore.self) var store
    var sync: JournalSync? = nil
    var navigationID: UUID? = nil
    let onShowPlayers: () -> Void
    @State private var name = ""
    @State private var renaming = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            PlayerDetail(player: store.me, sync: sync, onShowPlayers: onShowPlayers, showsTotalSessionCount: true)
                .toolbar { Button("Edit name") { name = store.me.name; renaming = true } }
                .navigationDestination(for: UUID.self) { SessionDetail(sessionID: $0) }
                .alert("Your name", isPresented: $renaming) { TextField("Name", text: $name); Button("Cancel", role: .cancel) {}; Button("Save") { let clean = name.trimmingCharacters(in: .whitespacesAndNewlines); if !clean.isEmpty { do { try store.renameMe(clean) } catch { self.error = error.localizedDescription } } } }
                .alert("Couldn’t save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        }
        .task { await sync?.refresh(checkAccount: true) }
        .id(navigationID)
    }
}
