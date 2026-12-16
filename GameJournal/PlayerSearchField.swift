import Contacts
import SwiftUI

private struct PlayerContactsKey: EnvironmentKey {
    static let defaultValue = PlayerContacts.device
}

extension EnvironmentValues {
    var playerContacts: PlayerContacts {
        get { self[PlayerContactsKey.self] }
        set { self[PlayerContactsKey.self] = newValue }
    }
}

struct PlayerSearchField: View {
    static let scrollID = "player-search-field"

    @Environment(\.playerContacts) private var playerContacts
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var search = PlayerSearch()
    @State private var contacts: [PlayerSearch.Contact]?
    @State private var contactLoadID: UUID?
    @State private var requestingPermission = false
    @State private var choosingPlayer: PlayerSearch.Match?
    @Environment(SessionSharing.self) private var sharing: SessionSharing?

    let players: [Player]
    let journalPlayers: [Player]
    let inGame: Set<UUID>
    let addPlayer: (Player) -> Void
    let revealField: () -> Void

    private var showsResults: Bool { searchFocused || (requestingPermission && !query.isEmpty) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(spacing: 0) {
            searchField.id(Self.scrollID)
            if showsResults {
                LazyVStack(spacing: 0) {
                    ForEach(search.matches(query: query, players: players, journalPlayers: journalPlayers,
                                           inGame: inGame, contacts: contacts, connected: sharing?.connectedPlayerIDs ?? [])) { match in
                        Divider().padding(.horizontal, 13)
                        row(for: match)
                    }
                }
            }
        }
        .background(.white.opacity(0.55), in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(showsResults ? Theme.forest : Theme.ink.opacity(0.2),
                               lineWidth: showsResults ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .confirmationDialog("A saved player has this name", isPresented: Binding(
            get: { choosingPlayer != nil }, set: { if !$0 { choosingPlayer = nil } }
        ), titleVisibility: .visible, presenting: choosingPlayer) { match in
            if case .contact(_, let id?) = match.choice, !inGame.contains(id) {
                Button("Use saved player \(match.name)") { add(match) }
            }
            Button("Add as a different player") {
                guard case .contact(let contact, _) = match.choice else { return }
                addPlayer(search.newPlayer(for: contact))
                closeSearch()
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Choose whether this is the same person. A matching name alone can’t identify a player.")
        }
        .onChange(of: searchFocused) { _, focused in
            if focused {
                revealField()
            } else if !requestingPermission {
                query = ""
            }
        }
        .onChange(of: query) {
            if contactLoadID == nil, searchFocused, !PlayerSearch.trimmedName(query).isEmpty {
                contactLoadID = UUID()
            }
        }
        .task(id: contactLoadID) {
            if contactLoadID != nil { await loadContacts() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            if searchFocused { revealField() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange).receive(on: RunLoop.main)) { _ in
            refreshContacts()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshContacts() }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.forest)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            TextField("Search or add a player", text: $query)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($searchFocused)
                .onSubmit(closeSearch)
                .accessibilityIdentifier("player-search")
                .frame(minHeight: 48)
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear player search")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, query.isEmpty ? 13 : 0)
    }

    @ViewBuilder private func row(for match: PlayerSearch.Match) -> some View {
        switch match.choice {
        case .player:
            if match.connected {
                playerRow(match, caption: "Connected for sharing", symbol: "link")
            } else {
                playerRow(match, caption: "Played before", symbol: "clock")
            }
        case .contact:
            playerRow(match, caption: "Contacts", symbol: "person.crop.rectangle")
        case .create:
            Button { select(match) } label: {
                rowLabel(Text("Create “\(match.name)”"), symbol: "person.badge.plus")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Create \(match.name)"))
        }
    }

    private func playerRow(_ match: PlayerSearch.Match, caption: LocalizedStringKey, symbol: String) -> some View {
        let detail = match.isInGame && !match.connected ? Text("In this game") : Text(caption)
        return Button { select(match) } label: {
            rowLabel(Text(match.name), caption: detail, connected: match.connected, symbol: symbol,
                     actionSymbol: match.isInGame ? "checkmark" : "plus")
        }
        .buttonStyle(.plain)
        .disabled(match.isInGame)
        .accessibilityLabel(match.isInGame ? Text(match.name) : Text("Add \(match.name)"))
        .accessibilityValue(match.isInGame && match.connected ? Text("Connected for sharing, in this game") : detail)
    }

    private func rowLabel(_ title: Text, caption: Text? = nil, connected: Bool = false,
                          symbol: String, actionSymbol: String? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .frame(minWidth: 32, minHeight: 32)
                .background(Theme.sage, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.subheadline.weight(.semibold))
                if let caption {
                    caption.font(connected ? .caption.weight(.semibold) : .caption)
                        .foregroundStyle(connected ? Theme.forest : Theme.ink.opacity(0.72))
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionSymbol {
                Image(systemName: actionSymbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func closeSearch() {
        query = ""
        searchFocused = false
    }

    private func select(_ match: PlayerSearch.Match) {
        guard showsResults, !match.isInGame else { return }
        if search.needsConfirmation(match) {
            choosingPlayer = match
        } else {
            add(match)
        }
    }

    private func add(_ match: PlayerSearch.Match) {
        addPlayer(search.player(for: match, in: players))
        closeSearch()
    }

    private func loadContacts() async {
        if playerContacts.needsPermission() {
            requestingPermission = true
            await playerContacts.requestPermission()
            guard !Task.isCancelled else { return }
            requestingPermission = false
            // The system prompt can temporarily take focus away from the field.
            if !query.isEmpty { searchFocused = true }
        }
        let names = await playerContacts.loadNames()
        guard !Task.isCancelled else { return }
        contacts = names
    }

    private func refreshContacts() {
        guard contactLoadID != nil, !requestingPermission else { return }
        contacts = nil
        contactLoadID = UUID()
    }
}
