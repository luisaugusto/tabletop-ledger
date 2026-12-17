import SwiftUI

struct RecapLinkControls {
    let links: SharedPlayerLinks
    let roster: [Player]
    let showsYou: Bool
    let edit: (Int) -> Void

    @ViewBuilder func control(row: Int, player: SharedSessionRecap.PlayerScore) -> some View {
        if links.keys[row] != nil {
            let id = links.players[row]
            let name = roster.first { !$0.isMe && $0.id == id }?.displayName(in: roster)
            Button { edit(row) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "link").font(.footnote)
                    Text(name ?? (id == nil ? String(localized: "Link") : String(localized: "Unavailable")))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.sage.opacity(id == nil ? 0 : 0.78), in: Capsule())
                .overlay {
                    if id == nil { Capsule().strokeBorder(Theme.forest.opacity(0.4)) }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Link for \(player.displayName), player \(row + 1)")
            .accessibilityValue(name ?? (id == nil ? String(localized: "Unlinked") : String(localized: "Unavailable")))
            .accessibilityIdentifier("shared-link-\(row)")
        } else if showsYou && row == links.proposedRow {
            Label("You", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .padding(.horizontal, 12)
        }
    }
}

struct SharedPlayerLinkView: View {
    struct Target: Identifiable {
        let session: ReceivedSession
        let row: Int
        let previous: UUID?
        var id: Int { row }
        var player: SharedSessionRecap.PlayerScore { session.recap.players[row] }
    }

    @Environment(JournalStore.self) private var journal
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let target: Target
    let sharing: SessionSharing
    @State private var query = ""
    @State private var choice: SharedPlayerSelection?
    @State private var creating = false
    @State private var newName = ""
    @State private var failed = false
    @State private var detent = PresentationDetent.fraction(0.9)

    private var counted: Bool {
        sharing.participation(for: target.session, calendar: calendar)?.isCounted == true
    }

    private var name: String { PlayerSearch.trimmedName(newName) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if creating { newPlayer } else { savedPlayers }
                    if typeSize.isAccessibilitySize { actions }
                }
                .padding(.horizontal, 20)
                .padding(.top, 26)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            if !typeSize.isAccessibilitySize {
                actions.padding(.horizontal, 20).padding(.vertical, 12)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .presentationBackground(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationDetents([.fraction(0.51), .fraction(0.9), .large], selection: $detent)
        .onChange(of: creating) { _, adding in
            detent = typeSize.isAccessibilitySize ? .large : .fraction(adding ? 0.51 : 0.9)
        }
        .alert("Couldn’t save this link", isPresented: $failed) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text("Check the latest recap and your Players list, then try again.")
        }
    }

    private var header: some View {
        let player = target.player
        let score = player.score.map { String(localized: "\($0) points") } ?? String(localized: "No score")
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if creating { Text("New player") }
                    else if target.previous != nil { Text("Edit link for \(player.displayName)") }
                    else { Text("Link \(player.displayName)") }
                }
                .font(.title2.bold())
                .foregroundStyle(Theme.forest)
                .accessibilityAddTraits(.isHeader)
                let prefix = creating ? "\(player.displayName) · " : ""
                Text("\(prefix)Player \(target.row + 1) · \(score)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink.opacity(0.75))
                if player.isWinner {
                    Label(target.session.recap.winnerCount > 1 ? "Co-winner" : "Winner", systemImage: "trophy.fill")
                        .foregroundStyle(Color(red: 0.45, green: 0.30, blue: 0.10))
                        .font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 34, height: 34)
                    .background(Theme.sage, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("cancel-player-link")
        }
    }

    private var savedPlayers: some View {
        let roster = journal.data.players
        let search = PlayerSearch.trimmedName(query)
        let results = roster.filter { !$0.isMe && (search.isEmpty || $0.name.localizedStandardContains(search)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let links = sharing.playerLinks(for: target.session)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.ink.opacity(0.75)).accessibilityHidden(true)
                TextField("Search saved players", text: $query,
                          prompt: Text("Search saved players").foregroundStyle(Theme.ink.opacity(0.75)))
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onChange(of: query) { _, _ in choice = nil }
                    .accessibilityIdentifier("search-linked-players")
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .linkPanel()

            Text("Saved players").font(.headline).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: 0) {
                if results.isEmpty {
                    Text(search.isEmpty ? "No saved players yet" : "No matching players")
                        .foregroundStyle(.secondary)
                        .padding()
                }
                ForEach(results) { player in
                    if player.id != results.first?.id { Divider().padding(.leading, 54) }
                    let other = links.players.first { $0.value == player.id && $0.key != target.row }?.key
                    let selected = choice == nil ? player.id == target.previous : choice == .existing(player)
                    Button { choice = .existing(player) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.fill").font(.title).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(player.displayName(in: roster)).font(.headline).foregroundStyle(Theme.ink)
                                Group {
                                    if let other { Text("Linked to player \(other + 1)") }
                                    else { Text(history(for: player)) }
                                }
                                .font(.footnote)
                                .foregroundStyle(Theme.ink.opacity(0.75))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if other != nil { Image(systemName: "link").accessibilityHidden(true) }
                            else { selectionMark(selected) }
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .contentShape(.rect)
                    }
                    .disabled(other != nil)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("saved-link-\(player.id.uuidString)")
                }
            }
            .linkPanel()
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(Theme.forest)
    }

    private var actions: some View {
        VStack(spacing: 16) {
            if creating {
                Button { creating = false } label: {
                    Label("Choose a saved player", systemImage: "chevron.left")
                        .font(.headline)
                        .foregroundStyle(Theme.forest)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityIdentifier("choose-saved-player")
            } else {
                alternatives
            }
            if !creating && choice == .remove {
                Text("The player will stay in your Players list.")
                    .font(.footnote)
                    .foregroundStyle(Theme.ink.opacity(0.75))
            }
            confirmButton
        }
    }

    private var alternatives: some View {
        VStack(spacing: 0) {
            Button {
                newName = target.player.displayName
                creating = true
            } label: {
                HStack {
                    Label("Create a new player", systemImage: "person.badge.plus")
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .contentShape(.rect)
            }
            .accessibilityIdentifier("create-linked-player")
            if target.previous != nil {
                Divider().padding(.leading, 54)
                Button { choice = .remove } label: {
                    HStack {
                        Label("Remove link", systemImage: "minus.circle")
                        Spacer()
                        selectionMark(choice == .remove)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(.rect)
                }
                .accessibilityIdentifier("unlink-player")
            }
        }
        .font(.body.weight(.medium))
        .linkPanel()
        .multilineTextAlignment(.leading)
        .foregroundStyle(Theme.forest)
    }

    private func history(for player: Player) -> String {
        let games = journal.data.sessions.filter { $0.entries.contains { $0.playerID == player.id } }
        guard let last = games.max(by: { $0.date < $1.date }) else { return String(localized: "No logged games") }
        return games.count == 1 ? String(localized: "1 game · Last played \(last.game)")
            : String(localized: "\(games.count) games · Last played \(last.game)")
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .opacity(selected ? 1 : 0.5)
            .accessibilityHidden(true)
    }

    private var newPlayer: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Name in your Players list").font(.subheadline.bold()).foregroundStyle(Theme.forest)
                TextField("Player name", text: $newName)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .linkPanel()
                    .accessibilityIdentifier("new-linked-player-name")
            }
            Label {
                if name.isEmpty {
                    Text("Enter a name to add this player. Only you can see the link.")
                } else if counted {
                    Text("You’ll add \(name) to Players and count one session together in Most played with. Only you can see the link.")
                } else {
                    Text("You’ll add \(name) to Players. The link is private and won’t count in your stats while this session is view only.")
                }
            } icon: {
                Image(systemName: "lock").foregroundStyle(Theme.forest)
            }
            .font(.subheadline)
            .foregroundStyle(Theme.ink.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var confirmButton: some View {
        let selection = creating ? .create(name) : choice
        return Button {
            guard let selection else { return }
            do {
                try sharing.saveLink(selection, row: target.row, in: target.session, replacing: target.previous)
                dismiss()
            } catch { failed = true }
        } label: {
            Group {
                if creating { Text("Add & link player") }
                else if choice == .remove { Text("Remove link") }
                else { Text("Save link") }
            }
            .modifier(PrimaryButton())
        }
        .disabled(creating ? name.isEmpty : choice == nil)
        .accessibilityIdentifier("confirm-player-link")
    }
}

private extension View {
    func linkPanel() -> some View {
        background(.white.opacity(0.76), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.forest.opacity(0.12))
                    .allowsHitTesting(false)
            }
    }
}
