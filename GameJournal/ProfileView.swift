import SwiftUI

struct ProfileView: View {
    @Environment(JournalStore.self) private var store
    @Environment(\.dynamicTypeSize) private var textSize
    var navigationID: UUID? = nil
    let onShowPlayers: () -> Void
    @State private var name = ""
    @State private var renaming = false
    @State private var error: String?
    @State private var today = Date()

    var body: some View {
        let me = store.me
        let journal = store.data
        let calendar = Calendar.current
        let stats = MeProfileStats(journal: journal, playerID: me.id, calendar: calendar, today: today)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        StatsCard(player: me, sessions: journal.sessions, linksToGames: true, onShowPlayers: onShowPlayers)
                        Text("Win rate uses sessions with a recorded winner. Shared wins count.")
                            .font(.caption)
                            .foregroundStyle(profileSecondary)
                            .padding(.horizontal, 4)
                    }
                    WeeklyActivityCard(weeks: stats.weeks, calendar: calendar)
                    highlights(stats)
                    ProfileSessionsLink(count: journal.sessions.count)
                    #if !DEBUG && !targetEnvironment(simulator)
                    if Bundle.main.bundleIdentifier == ProductAnalytics.productionBundleID {
                        AnalyticsPreference()
                        DiagnosticsPreference()
                    }
                    #endif
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .background(Theme.cream)
            .navigationTitle(me.name)
            .navigationDestination(for: SessionRoute.self) { $0.destination }
            .toolbarBackground(Theme.cream, for: .navigationBar)
            .toolbar {
                Button("Edit name") {
                    name = store.me.name
                    renaming = true
                }
            }
            .alert("Your name", isPresented: $renaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    do {
                        try store.renameMe(clean)
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }
            .alert("Couldn’t save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
        }
        .id(navigationID)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today = Date()
        }
    }

    private func highlights(_ stats: MeProfileStats) -> some View {
        let stacked = textSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            ProfileHighlightTile(title: "Most-played game", icon: "dice.fill", emptyLabel: "No games played yet",
                                 highlight: stats.mostPlayedGame, minHeight: stacked ? 0 : 86)
                .accessibilityIdentifier("profile-most-played-game")
            ProfileHighlightTile(title: "Most played with", icon: "person.2.fill", emptyLabel: "No shared sessions yet",
                                 highlight: stats.mostPlayedWith, minHeight: stacked ? 0 : 86)
                .accessibilityIdentifier("profile-most-played-with")
        }
    }
}

#if !DEBUG && !targetEnvironment(simulator)
private struct AnalyticsPreference: View {
    @AppStorage(ProductAnalytics.preferenceKey) private var sharesAnalytics = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Share usage analytics", isOn: $sharesAnalytics)
                .tint(Theme.forest)
            Text("Optional. Sends counts for new sessions and Play Again use to PostHog. No journal content is sent. You can turn this off anytime.")
                .font(.footnote)
                .foregroundStyle(profileSecondary)
        }
        .padding(16)
        .profileCard()
    }
}
#endif

private struct DiagnosticsPreference: View {
    @Environment(JournalStore.self) private var store
    @AppStorage(JournalDiagnostics.preferenceKey) private var sharesDiagnostics = false

    var body: some View {
        let sharing = Binding(get: { sharesDiagnostics }, set: { enabled in
            if !enabled { store.diagnostics.cancelPendingRequests() }
            sharesDiagnostics = enabled
        })
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Share diagnostics", isOn: sharing)
                .tint(Theme.forest)
            Text("Optional. Sends the failed action, a failure code, and the app version and build to PostHog when a journal write fails.")
                .font(.footnote)
                .foregroundStyle(profileSecondary)
        }
        .padding(16)
        .profileCard()
    }
}

struct ProfileSessionsLink: View {
    let count: Int

    var body: some View {
        let countLabel = Text("\(count) logged").font(.subheadline).foregroundStyle(profileSecondary)
        let shape = RoundedRectangle(cornerRadius: 16)
        NavigationLink(value: SessionRoute.allSessions) {
            HStack(spacing: 12) {
                Image(systemName: "list.bullet").accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("See all sessions")
                        Spacer(minLength: 8)
                        countLabel
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("See all sessions")
                        countLabel
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.forest)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Theme.sage.opacity(0.72), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("See all sessions")
        .accessibilityValue(Text(verbatim: SessionHistoryCount.accessibilityLabel(for: count)))
        .accessibilityIdentifier("profile-all-sessions")
    }
}

private let profileSecondary = Theme.ink.opacity(0.78)

private extension View {
    func profileCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return background(.white.opacity(0.62), in: shape)
            .overlay(shape.strokeBorder(Theme.ink.opacity(0.07)).allowsHitTesting(false))
    }
}

private func sessionCount(_ count: Int) -> String {
    count == 1 ? "1 session" : "\(count.formatted()) sessions"
}

private struct ProfileHighlightTile: View {
    let title: LocalizedStringKey
    let icon: String
    let emptyLabel: LocalizedStringKey
    let highlight: MeProfileStats.Highlight
    let minHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(profileSecondary)
            }
            if highlight.names.isEmpty {
                Text(emptyLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
            } else {
                Text(highlight.names.formatted(.list(type: .and)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                let count = sessionCount(highlight.count)
                Text(highlight.names.count > 1 ? "\(count) each" : count)
                    .font(.caption)
                    .foregroundStyle(profileSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .padding(14)
        .profileCard()
        .accessibilityElement(children: .combine)
    }
}

private struct WeeklyActivityCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption2) private var axisLabelHeight: CGFloat = 12
    let weeks: [MeProfileStats.Week]
    let calendar: Calendar

    private var total: Int { weeks.reduce(0) { $0 + $1.count } }
    private var shortDate: Date.FormatStyle {
        Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if total == 0 {
                Text("No sessions in this period.")
                    .font(.subheadline)
                    .foregroundStyle(profileSecondary)
                    .frame(minHeight: 58, alignment: .leading)
            } else if textSize.isAccessibilitySize {
                ForEach(weeks) { week in
                    Text(weekDescription(week))
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink)
                }
            } else if let first = weeks.first, let current = weeks.last {
                activityAccessibility(chart(first: first, current: current))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .profileCard()
    }

    private var header: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        let totalLabel = Text(sessionCount(total)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.forest)
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text("Sessions per week")
                    .font(.headline)
                    .foregroundStyle(Theme.forest)
                    .accessibilityAddTraits(.isHeader)
                Text("Past \(MeProfileStats.weekCount) weeks")
                    .font(.caption)
                    .foregroundStyle(profileSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if total == 0 || textSize.isAccessibilitySize {
                activityAccessibility(totalLabel)
            } else {
                totalLabel.accessibilityHidden(true)
            }
        }
    }

    private func activityAccessibility(_ content: some View) -> some View {
        let active = weeks.filter { $0.count > 0 }.count
        let activeWeeks = active == 1 ? "1 week" : "\(active) weeks"
        let current = sessionCount(weeks.last?.count ?? 0)
        let summary = "\(sessionCount(total)) over \(MeProfileStats.weekCount) weeks. \(activeWeeks) with play. \(current) this week."
        return content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekly activity")
            .accessibilityValue(summary)
            .accessibilityCustomContent("Weekly counts", Text(weeks.map(weekDescription).joined(separator: ". ")))
            .accessibilityIdentifier("profile-weekly-activity")
    }

    private func weekDescription(_ week: MeProfileStats.Week) -> String {
        "Week of \(week.start.formatted(shortDate.year())), \(sessionCount(week.count))"
    }

    private func chart(first: MeProfileStats.Week, current: MeProfileStats.Week) -> some View {
        let maximum = weeks.map(\.count).max() ?? 1
        let plotHeight: CGFloat = 76
        let rule = Theme.ink.opacity(0.13)
        return HStack(alignment: .top, spacing: 8) {
            VStack {
                Text(maximum, format: .number)
                Spacer(minLength: 0)
                Text("0")
            }
            .font(.caption2.monospacedDigit())
            .frame(height: plotHeight + axisLabelHeight)
            .offset(y: -axisLabelHeight / 2)

            VStack(spacing: 7) {
                ZStack(alignment: .bottom) {
                    VStack {
                        Rectangle().fill(rule).frame(height: 1)
                        Spacer(minLength: 0)
                        Rectangle().fill(rule).frame(height: 1)
                    }
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(weeks) { week in
                            if week.count == 0 {
                                Capsule().fill(rule)
                                    .frame(height: 2)
                                    .scaleEffect(x: 0.65, y: 1)
                            } else {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(week.id == current.id ? Theme.rust : Theme.forest)
                                    .frame(height: plotHeight * CGFloat(week.count) / CGFloat(maximum))
                            }
                        }
                    }
                }
                .frame(height: plotHeight)

                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text(first.start, format: shortDate)
                        Spacer(minLength: 4)
                        Text(weeks[weeks.count / 2].start, format: shortDate)
                        Spacer(minLength: 4)
                        Text("This week").fontWeight(.semibold)
                    }
                    HStack {
                        Text(first.start, format: shortDate)
                        Spacer(minLength: 4)
                        Text("This week").fontWeight(.semibold)
                    }
                }
                .font(.caption)
            }
        }
        .foregroundStyle(profileSecondary)
    }
}
