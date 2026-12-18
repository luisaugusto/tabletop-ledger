import PostHog
import SwiftUI
import UIKit

extension SessionListItem {
    var route: SessionRoute {
        switch self {
        case .logged(let session): .session(session.id)
        case .shared(let id, _, _): .sharedSession(id)
        }
    }

    func identifier(in list: String) -> String {
        switch self {
        case .logged(let session): "\(list)-session-\(session.id.uuidString)"
        case .shared: "\(list)-shared-session"
        }
    }
}

struct AllSessionsView: View {
    @Environment(JournalStore.self) private var store
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(SessionSelection.self) private var selection: SessionSelection?
    @State private var filters: SessionFilters
    @State private var showingFilters = false

    init(initialFilter: SessionFilter? = nil, sharedOnly: Bool = false) {
        var filters = SessionFilters(sharedOnly: sharedOnly)
        if case .gameTitle(let title)? = initialFilter {
            filters.gameTitle = JournalData.gameTitleLabel(title)
        }
        _filters = State(initialValue: filters)
    }

    private var playCalendar: Calendar {
        var playCalendar = calendar
        playCalendar.timeZone = timeZone
        return playCalendar
    }

    var body: some View {
        let shared = sharing?.visibleRecaps ?? []
        let sessions = filters.listItems(in: store.data, shared: shared, calendar: playCalendar,
                                         confirmed: sharing?.confirmedPlays(calendar: playCalendar) ?? [])

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    resultsSummary(matchCount: sessions.count, sharedCount: shared.count)
                    if !filters.isEmpty {
                        SessionFilterChipLayout {
                            ForEach(SessionFilterField.allCases) { field in
                                if let value = field.value(in: filters, journal: store.data, calendar: playCalendar, locale: locale) {
                                    chip(value, id: field.rawValue, label: field.removalLabel(for: value)) {
                                        field.remove(from: &filters)
                                    }
                                }
                            }
                            if filters.sharedOnly {
                                chip(Text("Shared sessions"), id: "shared", label: Text("Remove shared sessions filter")) {
                                    filters.sharedOnly = false
                                }
                            }
                        }
                    }
                }

                if sessions.isEmpty {
                    emptyResults
                }
                ForEach(sessions) { session in
                    SessionLink(route: session.route) {
                        SessionCard(session: session)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(session.identifier(in: "all-sessions"))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .background(Theme.cream)
        .onChange(of: sessions.map(\.route), initial: true) { _, routes in
            selection?.reconcile(with: routes)
        }
        .navigationTitle("All Sessions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SessionFilterToolbarButton(filterCount: filters.count) { showingFilters = true }
                    .frame(width: 44, height: 44)
            }
        }
        .sheet(isPresented: $showingFilters) {
            SessionFilterSheet(initial: filters, journal: store.data, calendar: playCalendar) {
                filters = $0
                PostHogSDK.shared.capture("session_filters_applied", properties: ["filter_count": $0.count])
            }
        }
    }

    private func resultsSummary(matchCount: Int, sharedCount: Int) -> some View {
        let total = store.data.sessions.count + sharedCount
        let unfilteredCount: LocalizedStringKey
        if sharedCount > 0 {
            unfilteredCount = total == 1 ? "1 shared session" : "\(total) sessions · \(sharedCount) shared"
        } else {
            unfilteredCount = total == 1 ? "1 logged session" : "\(total) logged sessions"
        }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(filters.isEmpty ? unfilteredCount : "\(matchCount) of \(total) sessions")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("session-result-count")
            Spacer(minLength: 0)
            if !filters.isEmpty {
                Button { filters = SessionFilters() } label: {
                    Text("Clear all")
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(Theme.forest)
                .accessibilityLabel("Clear all filters")
                .accessibilityIdentifier("clear-session-filters")
            }
        }
    }

    @ViewBuilder private var emptyResults: some View {
        if filters.isEmpty {
            ContentUnavailableView("No sessions yet", systemImage: "dice")
                .frame(maxWidth: .infinity)
        } else {
            ContentUnavailableView {
                Label("No matching sessions", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("Remove a filter or clear all to see more sessions.")
            } actions: {
                Button { showingFilters = true } label: {
                    Text("Edit filters").frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            }
            .foregroundStyle(Theme.forest)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    private func chip(_ value: Text, id: String, label: Text, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 7) {
                value.fixedSize(horizontal: false, vertical: true)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Theme.sage.opacity(0.78), in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.forest.opacity(0.16)) }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("remove-filter-\(id)")
    }
}

// A SwiftUI toolbar Button drops its accessibility value on some iOS versions.
private struct SessionFilterToolbarButton: UIViewRepresentable {
    let filterCount: Int
    let openFilters: () -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "slider.horizontal.3"), for: .normal)
        button.tintColor = UIColor(Theme.forest)
        button.largeContentTitle = String(localized: "Filters")
        button.accessibilityLabel = String(localized: "Filter sessions")
        button.accessibilityIdentifier = "session-filters"
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.accessibilityValue = filterCount == 1
            ? String(localized: "1 active filter")
            : String(localized: "\(filterCount) active filters")
        button.addAction(UIAction(identifier: UIAction.Identifier("open-session-filters")) { _ in
            openFilters()
        }, for: .primaryActionTriggered)
    }
}

private struct SessionFilterSheet: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .body) private var iconWidth = 22.0
    @State private var draft: SessionFilters
    let journal: JournalData
    let calendar: Calendar
    let apply: (SessionFilters) -> Void

    init(initial: SessionFilters, journal: JournalData, calendar: Calendar, apply: @escaping (SessionFilters) -> Void) {
        _draft = State(initialValue: initial)
        self.journal = journal
        self.calendar = calendar
        self.apply = apply
    }

    var body: some View {
        let count = draft.listItems(in: journal, shared: sharing?.visibleRecaps ?? [], calendar: calendar,
                                    confirmed: sharing?.confirmedPlays(calendar: calendar) ?? []).count
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(SessionFilterField.allCases) { field in
                        filterRow(field)
                        Divider().padding(.leading, iconWidth + 24)
                    }
                    Toggle(isOn: $draft.sharedOnly) {
                        HStack(spacing: 10) {
                            Image(systemName: "eye")
                                .foregroundStyle(Theme.forest)
                                .frame(width: iconWidth)
                                .accessibilityHidden(true)
                            Text("Shared sessions")
                                .foregroundStyle(Theme.ink)
                        }
                    }
                    .accessibilityIdentifier("filter-shared-sessions")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .frame(minHeight: 52)
                }
                .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.ink.opacity(0.10)) }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(Theme.cream)
            .navigationTitle("Filter sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Reset") { draft = SessionFilters() }
                        .disabled(draft.isEmpty)
                        .accessibilityLabel("Reset draft filters")
                        .accessibilityIdentifier("reset-draft-filters")
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    apply(draft)
                    dismiss()
                } label: {
                    Text(count == 1 ? "Show 1 session" : "Show \(count) sessions")
                        .multilineTextAlignment(.center)
                        .modifier(PrimaryButton())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Theme.cream)
                .accessibilityIdentifier("apply-session-filters")
            }
        }
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.56), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.cream)
        .environment(\.calendar, calendar)
    }

    private func filterRow(_ field: SessionFilterField) -> some View {
        let value = field.value(in: draft, journal: journal, calendar: calendar, locale: locale) ?? Text(field.anyTitle)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 8))
        return NavigationLink {
            editor(for: field)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: field.icon)
                    .foregroundStyle(Theme.forest)
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
                layout {
                    Text(field.title)
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    value.font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(field.title))
        .accessibilityValue(value)
        .accessibilityIdentifier("edit-filter-\(field.rawValue)")
    }

    @ViewBuilder private func editor(for field: SessionFilterField) -> some View {
        switch field {
        case .game:
            let titles = journal.sessionGameTitles(including: sharing?.received.map(\.recap.game) ?? [])
            SessionFilterChoices(field: field, choices: titles.map { ($0, $0) },
                                 selected: $draft.gameTitle, searchPrompt: "Find a game") { lhs, rhs in
                lhs.map(JournalData.gameTitleKey) == rhs.map(JournalData.gameTitleKey)
            }
        case .outcome:
            SessionFilterChoices(field: field, choices: SessionOutcome.allCases.map { ($0.title, $0) },
                                 selected: $draft.outcome,
                                 details: "Shared wins count as wins. Wins and losses require your participation and a recorded winner.")
        case .player:
            let players = journal.players.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            SessionFilterChoices(field: field, choices: players.map { ($0.name, $0.id) },
                                 selected: $draft.playerID, searchPrompt: "Find a player")
        case .date:
            SessionDateFilterEditor(selected: $draft.playDate, calendar: calendar)
        }
    }
}

private struct SessionFilterChoices<Value: Hashable>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let field: SessionFilterField
    let choices: [(title: String, value: Value)]
    @Binding var selected: Value?
    var searchPrompt: LocalizedStringKey?
    var details: LocalizedStringKey?
    var sameChoice: (Value?, Value?) -> Bool = (==)

    var body: some View {
        Group {
            if let searchPrompt {
                list.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(searchPrompt))
            } else {
                list
            }
        }
        .navigationTitle(field.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var list: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = choices.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
        return List {
            Section {
                if search.isEmpty {
                    choice(Text(field.anyTitle), value: nil)
                }
                ForEach(matches, id: \.value) { item in
                    choice(Text(verbatim: item.title), value: item.value)
                }
            } footer: {
                if let details { Text(details) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.cream)
        .overlay {
            if matches.isEmpty && !search.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    private func choice(_ title: Text, value: Value?) -> some View {
        let isSelected = sameChoice(selected, value)
        return Button {
            selected = value
            dismiss()
        } label: {
            HStack {
                title.foregroundStyle(Theme.ink)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Theme.forest)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SessionDateFilterEditor: View {
    private enum Option: Equatable {
        case range
        case preset(SessionDatePreset)
    }

    @Environment(\.dismiss) private var dismiss
    @Binding var selected: SessionDateFilter?
    @State private var option: Option?
    @State private var from: Date
    @State private var through: Date
    private let today: Date

    init(selected: Binding<SessionDateFilter?>, calendar: Calendar) {
        _selected = selected
        let today = calendar.startOfDay(for: .now)
        self.today = today

        let option: Option?
        var dates = today...today
        switch selected.wrappedValue {
        case .range(let range):
            option = .range
            dates = range
        case .preset(let preset):
            option = .preset(preset)
        case nil:
            option = nil
        }
        _option = State(initialValue: option)
        _from = State(initialValue: dates.lowerBound)
        _through = State(initialValue: dates.upperBound)
    }

    var body: some View {
        List {
            choice("Date Range", option: .range)
            if option == .range {
                rangePickers
            }
            ForEach(SessionDatePreset.allCases, id: \.self) { preset in
                choice(preset.title, option: .preset(preset))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.cream)
        .navigationTitle("Play date")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Reset") {
                    option = nil
                    from = today
                    through = today
                }
                .disabled(option == nil)
                .accessibilityLabel("Reset date filter")
                .accessibilityIdentifier("reset-date-filter")
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                selected = switch option {
                case .range: .range(from...through)
                case .preset(let preset): .preset(preset)
                case nil: nil
                }
                dismiss()
            } label: {
                Text("Apply").modifier(PrimaryButton())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.cream)
            .accessibilityIdentifier("apply-date-filter")
        }
    }

    private var rangePickers: some View {
        VStack(alignment: .leading, spacing: 4) {
            DatePicker("From", selection: $from, in: ...through, displayedComponents: .date)
                .frame(minHeight: 44)
                .accessibilityIdentifier("date-range-from")
            DatePicker("Through", selection: $through, in: from..., displayedComponents: .date)
                .frame(minHeight: 44)
                .accessibilityIdentifier("date-range-through")
            Text("Sessions played on either boundary day are included.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .datePickerStyle(.compact)
        .padding(.leading, 12)
    }

    private func choice(_ title: LocalizedStringKey, option: Option) -> some View {
        let isSelected = self.option == option
        return Button { self.option = option } label: {
            HStack {
                Text(title).foregroundStyle(Theme.ink)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Theme.forest)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private enum SessionFilterField: String, CaseIterable, Identifiable {
    case game, outcome, player, date

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .game: "Game"
        case .outcome: "My outcome"
        case .player: "Player"
        case .date: "Play date"
        }
    }

    var anyTitle: LocalizedStringKey {
        switch self {
        case .game: "Any game"
        case .outcome: "Any outcome"
        case .player: "Any player"
        case .date: "All dates"
        }
    }

    var icon: String {
        switch self {
        case .game: "dice"
        case .outcome: "trophy"
        case .player: "person"
        case .date: "calendar"
        }
    }

    func value(in filters: SessionFilters, journal: JournalData, calendar: Calendar, locale: Locale) -> Text? {
        switch self {
        case .game:
            return filters.gameTitle.map { $0.isEmpty ? Text("Untitled game") : Text(verbatim: $0) }
        case .outcome:
            return filters.outcome.map { Text(verbatim: $0.title) }
        case .player:
            guard let playerID = filters.playerID else { return nil }
            let name = journal.players.first { $0.id == playerID }?.name
            return name.map { Text(verbatim: $0) } ?? Text("Unknown player")
        case .date:
            switch filters.playDate {
            case .range(let dates):
                let formatter = DateIntervalFormatter()
                formatter.locale = locale
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.dateStyle = .medium
                formatter.timeStyle = .none
                return Text(verbatim: formatter.string(from: dates.lowerBound, to: dates.upperBound))
            case .preset(let preset):
                return Text(preset.title)
            case nil:
                return nil
            }
        }
    }

    func removalLabel(for value: Text) -> Text {
        switch self {
        case .game: Text("Remove game filter, \(value)")
        case .outcome: Text("Remove my outcome filter, \(value)")
        case .player: Text("Remove player filter, \(value)")
        case .date: Text("Remove play date filter, \(value)")
        }
    }

    func remove(from filters: inout SessionFilters) {
        switch self {
        case .game: filters.gameTitle = nil
        case .outcome: filters.outcome = nil
        case .player: filters.playerID = nil
        case .date: filters.playDate = nil
        }
    }
}

private extension SessionOutcome {
    var title: String {
        switch self {
        case .wins: String(localized: "Wins")
        case .losses: String(localized: "Losses")
        }
    }
}

private extension SessionDatePreset {
    var title: LocalizedStringKey {
        switch self {
        case .lastWeek: "Last Week"
        case .lastMonth: "Last Month"
        case .lastYear: "Last Year"
        }
    }
}

private struct SessionFilterChipLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width + 8 }
        let frames = chipFrames(width: width, subviews: subviews)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, chipFrames(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func chipFrames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        return subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width <= width ? ideal : subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight
                rowHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + 8
            rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}
