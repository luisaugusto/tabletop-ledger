import SwiftUI
import PhotosUI
import AVFoundation

struct SessionEditor: View {
    private struct SubtotalField: Hashable {
        let entryID: UUID
        let categoryID: UUID
    }

    private struct PlayerChoice: Identifiable {
        let name: String
        var clearsManualName = false
        var id: String { name }
    }

    @Environment(JournalStore.self) var store
    @Environment(\.dismiss) var dismiss
    @Environment(\.boardGameGeekCatalog) private var boardGameGeek
    @Environment(\.dynamicTypeSize) private var typeSize
    @State var session: GameSession
    @State var players: [Player]
    @State private var selectedScoreFormat: ScoreFormat
    @FocusState private var gameNameFocused: Bool
    @State private var catalogRequestID = UUID()
    @State private var newPlayer = ""
    @State private var expandedEntryID: UUID?
    @State private var showingCategories = false
    @State private var playerToRemove: Entry?
    @State private var subtotalToReveal: SubtotalField?
    @FocusState private var focusedSubtotal: SubtotalField?
    @State private var showContacts = false
    @State private var showMissingName = false
    @State private var playerChoice: PlayerChoice?
    @State private var photoItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var error: String?
    @State private var importing = false
    @State private var discard = false
    private let creationSource: SessionCreationSource
    private let onSave: (UUID) -> Void

    init(
        session: GameSession,
        players: [Player],
        creationSource: SessionCreationSource = .manual,
        onSave: @escaping (UUID) -> Void = { _ in }
    ) {
        _session = State(initialValue: session)
        _players = State(initialValue: players)
        _selectedScoreFormat = State(initialValue: session.scoreFormat)
        self.creationSource = creationSource
        self.onSave = onSave
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section("Game name") { gameNameField }
                    section("Date") { DatePicker("Played on", selection: $session.date, displayedComponents: .date).datePickerStyle(.compact) }
                    section("Session photo · optional") {
                        if session.photo != nil { PhotoTile(data: session.photo).frame(height: 170).clipShape(RoundedRectangle(cornerRadius: 16)); Button("Remove photo", role: .destructive) { session.photo = nil; photoItem = nil }.font(.caption) }
                        HStack {
                            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) { Label("Choose photo", systemImage: "photo") }
                            Spacer()
                            if UIImagePickerController.isSourceTypeAvailable(.camera) { Button { requestCamera() } label: { Label("Take photo", systemImage: "camera") } }
                        }.font(.subheadline.bold())
                        if importing { ProgressView("Preparing photo…") }
                        Text("Photos stay on this device with your journal.").font(.caption).foregroundStyle(.secondary)
                    }
                    playersAndScores
                    section("Session enjoyment") {
                        HStack(spacing: 13) { ForEach(1...5, id: \.self) { i in Button { session.rating = session.rating == i ? 0 : i } label: { Image(systemName: i <= session.rating ? "star.fill" : "star").font(.system(size: 30)).foregroundStyle(Theme.gold).frame(minHeight: 44) }.accessibilityLabel("\(i) stars").accessibilityAddTraits(session.rating == i ? .isSelected : []) } }.frame(maxWidth: .infinity)
                    }
                    section("Notes · optional") { TextField("The highlights, the rivalries, the rematch…", text: $session.notes, axis: .vertical).lineLimit(4...8).padding(13).background(fieldBackground) }
                    Button { save() } label: { Text("Save session").modifier(PrimaryButton()) }.disabled(trimmedGameName.isEmpty || session.entries.isEmpty || importing)
                }.padding(22)
            }
            .accessibilityIdentifier("session-editor-scroll")
            .scrollDismissesKeyboard(gameNameFocused ? .never : .interactively)
            .task(id: subtotalToReveal) {
                if let field = subtotalToReveal {
                    scroll.scrollTo(field, anchor: .center)
                    subtotalToReveal = nil
                }
            }
        }
        .background(Theme.cream).foregroundStyle(Theme.ink).navigationTitle(store.data.sessions.contains { $0.id == session.id } ? "Edit session" : "Log a game").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { discard = true } } }
        .interactiveDismissDisabled()
        .confirmationDialog("Discard unsaved changes?", isPresented: $discard, titleVisibility: .visible) { Button("Discard changes", role: .destructive) { dismiss() }; Button("Keep editing", role: .cancel) {} }
        .alert("Couldn’t complete that", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        .sheet(isPresented: $showCamera) { CameraPicker { image in if let image { session.photo = resized(image) }; showCamera = false } }
        .background {
            ContactPicker(isPresented: showContacts) { outcome in
                showContacts = false
                resolvePickedContact(outcome)
            }
        }
        .sheet(item: $playerChoice, content: playerChoiceSheet)
        .alert("No name to add", isPresented: $showMissingName) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("You can enter the player’s name in the editor.")
        }
        .task(id: photoItem) {
            guard let photoItem else { return }
            importing = true
            defer { importing = false }
            do {
                guard let data = try await photoItem.loadTransferable(type: Data.self), let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
                guard !Task.isCancelled else { return }
                session.photo = resized(image)
            } catch { if !Task.isCancelled { self.error = "That photo couldn’t be loaded. Try another photo." } }
        }
    }

    private var trimmedGameName: String { session.game.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var gameNameField: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("e.g. Everdell", text: Binding(get: { session.game }, set: { title in
                guard title != session.game else { return }
                if title.trimmingCharacters(in: .whitespacesAndNewlines) != trimmedGameName {
                    catalogRequestID = UUID()
                }
                session.game = title
            }))
                .accessibilityLabel("Game name")
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(finishGameNameEditing)
                .focused($gameNameFocused)
                .padding(13)
                .background(.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(gameNameFocused ? Theme.forest : Theme.ink.opacity(0.2),
                                      lineWidth: gameNameFocused ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
            if gameNameFocused {
                let titles = GameSession.recentTitles(in: store.data.sessions, matching: session.game)
                if !titles.isEmpty {
                    GameTitleSuggestions(heading: "Recent games", titles: titles) { title in
                        session.game = title
                        finishGameNameEditing()
                    }
                }
                let query = trimmedGameName
                if !query.isEmpty {
                    if let boardGameGeek {
                        BoardGameGeekSuggestions(catalog: boardGameGeek, query: query) { match in
                            session.game = match.title.trimmingCharacters(in: .whitespacesAndNewlines)
                            session.boardGameGeekID = match.id
                            finishGameNameEditing()
                        }
                        // A repeated query must still get a fresh view and cancel the earlier task.
                        .id(catalogRequestID)
                    }
                    Button(action: finishGameNameEditing) {
                        Label("Use “\(query)”", systemImage: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.forest)
                    .accessibilityIdentifier("use-manual-title")
                }
            }
        }
    }

    private func finishGameNameEditing() {
        gameNameFocused = false
        catalogRequestID = UUID()
    }

    private var playersAndScores: some View {
        section("Players & scores") {
            if typeSize.isAccessibilitySize {
                scoreFormatPicker.pickerStyle(.menu)
            } else {
                scoreFormatPicker.pickerStyle(.segmented)
            }

            if session.scoreFormat == .breakdown {
                manageCategoriesButton
                VStack(spacing: 8) {
                    ForEach($session.entries) { $entry in breakdownCard($entry) }
                }
            } else {
                ForEach($session.entries) { $entry in singleScoreRow($entry) }
            }

            Text("Scores are optional. Tap a trophy to mark each winner.")
                .font(.caption).foregroundStyle(.secondary)
            addPlayerControls
            Text("Select multiple winners for a tie or team victory, or leave all unselected when there’s no recorded winner.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: selectedScoreFormat) { _, format in
            guard format != session.scoreFormat else { return }
            guard session.scoreFormat == .single || validateSubtotals() else {
                selectedScoreFormat = session.scoreFormat
                return
            }
            focusedSubtotal = nil
            session.scoreFormat = format
        }
        .onChange(of: hasBreakdownCards, initial: true) { _, hasCards in
            if hasCards && expandedEntryID == nil {
                expandedEntryID = session.entries.first?.id
            }
        }
        .sheet(isPresented: $showingCategories) { ScoreCategoriesSheet(session: $session) }
        .alert("Remove player?", isPresented: Binding(
            get: { playerToRemove != nil },
            set: { if !$0 { playerToRemove = nil } }
        ), presenting: playerToRemove) { entry in
            Button("Remove player", role: .destructive) {
                session.entries.removeAll { $0.id == entry.id }
                if expandedEntryID == entry.id { expandedEntryID = nil }
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text("This removes \(playerName(entry.playerID)) and their scores in both formats from this session.")
        }
    }

    private var hasBreakdownCards: Bool {
        session.scoreFormat == .breakdown && !session.scoreCategories.isEmpty && !session.entries.isEmpty
    }

    private var scoreFormatPicker: some View {
        Picker("Score format", selection: $selectedScoreFormat) {
            Text("Single score").tag(ScoreFormat.single)
            Text("Score breakdown").tag(ScoreFormat.breakdown)
        }
    }

    private var manageCategoriesButton: some View {
        let title: LocalizedStringKey = session.scoreCategories.isEmpty ? "Add score categories" : "Manage categories"
        return Button {
            focusedSubtotal = nil
            showingCategories = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "list.bullet").frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text("Shared by all players").font(.caption).foregroundStyle(Theme.ink.opacity(0.75))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(Theme.sage, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityHint("Shared by all players")
    }

    private var playerHeaderLayout: AnyLayout {
        if typeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .trailing, spacing: 4))
        } else {
            AnyLayout(HStackLayout(spacing: 6))
        }
    }

    private func singleScoreRow(_ entry: Binding<Entry>) -> some View {
        let name = playerName(entry.wrappedValue.playerID)
        return playerHeaderLayout {
            HStack(spacing: 8) {
                Text(name).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                TextField("Score", text: entry.score)
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
                    .frame(width: 86)
                    .frame(minHeight: 44)
                    .background(fieldBackground)
                    .accessibilityLabel("Score for \(name)")
            }
            playerActions(entry, name: name)
        }
    }

    private func breakdownCard(_ entry: Binding<Entry>) -> some View {
        let id = entry.wrappedValue.id
        let name = playerName(entry.wrappedValue.playerID)
        let hasCategories = !session.scoreCategories.isEmpty
        let isExpanded = hasCategories && expandedEntryID == id
        let total = session.finalScore(for: entry.wrappedValue)
        let spokenTotal = total ?? String(localized: "No score")
        let shape = RoundedRectangle(cornerRadius: 14)

        return VStack(spacing: 0) {
            playerHeaderLayout {
                let header = breakdownHeader(name: name, total: total, hasCategories: hasCategories, isExpanded: isExpanded)
                if hasCategories {
                    Button {
                        focusedSubtotal = nil
                        expandedEntryID = isExpanded ? nil : id
                    } label: {
                        header.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityValue(isExpanded ? Text("Expanded, total \(spokenTotal)") : Text("Collapsed, total \(spokenTotal)"))
                } else {
                    header.accessibilityElement(children: .combine)
                }
                playerActions(entry, name: name)
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)

            if isExpanded {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.scoreCategories) { category in
                        subtotalRow(entry, category: category, name: name)
                    }
                }
                .padding(.leading, typeSize.isAccessibilitySize ? 14 : 34)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
            }
        }
        .background(.white.opacity(0.52), in: shape)
        .overlay { shape.strokeBorder(Theme.ink.opacity(0.11)).allowsHitTesting(false) }
    }

    private func breakdownHeader(name: String, total: String?, hasCategories: Bool, isExpanded: Bool) -> some View {
        HStack(spacing: 8) {
            if hasCategories {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .frame(width: 14)
                    .accessibilityHidden(true)
            }
            Text(name).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text("Total").font(.caption2).foregroundStyle(Theme.ink.opacity(0.75))
                Text(total ?? "—")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.forest)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityLabel(total ?? String(localized: "No score"))
            }
        }
        .frame(minHeight: 52)
    }

    private func subtotalRow(_ entry: Binding<Entry>, category: ScoreCategory, name: String) -> some View {
        let field = SubtotalField(entryID: entry.wrappedValue.id, categoryID: category.id)
        let showsError = entry.wrappedValue.subtotal(for: category.id) == .invalid && focusedSubtotal != field
        let text = Binding(
            get: { entry.wrappedValue.subtotals[category.id, default: ""] },
            set: { entry.wrappedValue.subtotals[category.id] = $0.isEmpty ? nil : $0 }
        )
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        let shape = RoundedRectangle(cornerRadius: 10)

        return VStack(alignment: .leading, spacing: 4) {
            layout {
                Text(category.name).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TextField("—", text: text)
                    .font(.subheadline.monospacedDigit())
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.done)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
                    .frame(width: typeSize.isAccessibilitySize ? nil : 66)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.55), in: shape)
                    .overlay { shape.strokeBorder(showsError ? Theme.rust : Theme.ink.opacity(0.22)).allowsHitTesting(false) }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { focusedSubtotal = field })
                    .accessibilityLabel("\(category.name) subtotal for \(name)")
                    .accessibilityHint(showsError ? "Enter a whole number" : "")
                    .focused($focusedSubtotal, equals: field)
                    .onSubmit { focusedSubtotal = nil }
            }
            if showsError {
                Text("Enter a whole number.").font(.caption).foregroundStyle(Theme.rust)
            }
        }
        .id(field)
    }

    private func playerActions(_ entry: Binding<Entry>, name: String) -> some View {
        let isWinner = entry.wrappedValue.isWinner
        return HStack(spacing: 0) {
            Button {
                entry.wrappedValue.isWinner.toggle()
            } label: {
                Image(systemName: isWinner ? "trophy.fill" : "trophy")
                    .font(.title3)
                    .foregroundStyle(isWinner ? Theme.gold : .secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Winner for \(name)")
            .accessibilityValue(isWinner ? Text("Selected") : Text("Unselected"))

            Button {
                playerToRemove = entry.wrappedValue
            } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove \(name)")
        }
        .buttonStyle(.plain)
    }

    private var addPlayerControls: some View {
        let availablePlayers = players.filter { player in
            !session.entries.contains { $0.playerID == player.id }
        }
        return VStack(spacing: 10) {
            Menu {
                ForEach(availablePlayers) { player in
                    Button(playerLabel(player)) { addPlayer(player) }
                }
            } label: {
                Label("Add existing player", systemImage: "person.badge.plus")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Theme.sage, in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(availablePlayers.isEmpty)

            HStack(spacing: 12) {
                TextField("New player’s name", text: $newPlayer)
                    .textInputAutocapitalization(.words)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(fieldBackground)
                Button("Add", action: addManualPlayer)
                    .frame(minHeight: 44)
                    .disabled(newPlayer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            contactsButton
        }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.35))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(0.2)).allowsHitTesting(false) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func playerName(_ id: UUID) -> String {
        players.first { $0.id == id }.map(playerLabel) ?? "Player"
    }

    private var contactsButton: some View {
        Button {
            showContacts = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.rectangle").font(.title3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose from Contacts").font(.subheadline.weight(.semibold))
                    Text("Uses only the selected name").font(.caption).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(fieldBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose from Contacts")
        .accessibilityHint("Uses only the selected name")
    }

    private func resolvePickedContact(_ outcome: ContactPicker.Outcome) {
        switch outcome {
        case .selectedName(let name):
            if matchingPlayers(named: name).isEmpty {
                addPlayer(Player(name: name))
            } else {
                playerChoice = PlayerChoice(name: name)
            }
        case .missingName:
            showMissingName = true
        case .cancelled:
            break
        }
    }

    private func playerChoiceSheet(for choice: PlayerChoice) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Players with this name").font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(matchingPlayers(named: choice.name)) { player in
                        playerChoiceRow(player, choice: choice)
                        Divider()
                    }
                    Button {
                        finishPlayerChoice(choice, with: Player(name: choice.name))
                    } label: {
                        Label("Create a new player", systemImage: "person.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.forest)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
            }
            .background(Theme.cream)
            .foregroundStyle(Theme.ink)
            .navigationTitle("Add \(choice.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { playerChoice = nil }
                }
            }
        }
        .tint(Theme.forest)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.cream)
    }

    private func playerChoiceRow(_ player: Player, choice: PlayerChoice) -> some View {
        let name = playerLabel(player)
        let added = isInSession(player)
        let latestGame = store.data.sessions.lazy.filter { past in
            past.entries.contains { $0.playerID == player.id }
        }.max { $0.date < $1.date }?.game
        let detail = added ? "In this session" : latestGame.map { "Last played \($0)" } ?? "No past sessions"

        return Button {
            finishPlayerChoice(choice, with: player)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: "person.crop.circle").font(.title3).foregroundStyle(Theme.forest)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: added ? "checkmark" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.forest)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(added)
        .accessibilityLabel(name)
        .accessibilityValue(detail)
    }

    private func finishPlayerChoice(_ choice: PlayerChoice, with player: Player) {
        addPlayer(player)
        if choice.clearsManualName { newPlayer = "" }
        playerChoice = nil
    }

    private func matchingPlayers(named name: String) -> [Player] {
        players.filter {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func playerLabel(_ player: Player) -> String {
        let name = player.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = matchingPlayers(named: name)
        if matches.count > 1, let index = matches.firstIndex(where: { $0.id == player.id }) {
            return "\(name) (\(index + 1))"
        }
        return name
    }

    private func isInSession(_ player: Player) -> Bool {
        session.entries.contains { $0.playerID == player.id }
    }

    private func addManualPlayer() {
        let name = newPlayer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let matches = matchingPlayers(named: name)
        if matches.count > 1 {
            playerChoice = PlayerChoice(name: name, clearsManualName: true)
            return
        }
        addPlayer(matches.first ?? Player(name: name))
        newPlayer = ""
    }

    private func addPlayer(_ player: Player) {
        guard !isInSession(player) else { return }
        if !players.contains(where: { $0.id == player.id }) { players.append(player) }
        session.entries.append(Entry(playerID: player.id))
    }

    private func validateSubtotals() -> Bool {
        for entry in session.entries {
            if let category = session.scoreCategories.first(where: { entry.subtotal(for: $0.id) == .invalid }) {
                focusedSubtotal = nil
                expandedEntryID = entry.id
                subtotalToReveal = SubtotalField(entryID: entry.id, categoryID: category.id)
                return false
            }
        }
        return true
    }

    private func save() {
        session.game = trimmedGameName
        guard !session.game.isEmpty, !session.entries.isEmpty else { return }
        guard session.scoreFormat == .single || validateSubtotals() else { return }
        do {
            let sessionPlayers = players.filter { player in session.entries.contains { $0.playerID == player.id } }
            try store.save(session, players: sessionPlayers, creationSource: creationSource)
            onSave(session.id)
            dismiss()
        } catch {
            self.error = "Your session was not saved. \(error.localizedDescription)"
        }
    }
    private func requestCamera() {
        Task { let granted = await AVCaptureDevice.requestAccess(for: .video); if granted { showCamera = true } else { error = "Camera access is disabled. You can enable it in Settings or choose a photo instead." } }
    }
    private func resized(_ image: UIImage) -> Data? {
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.jpegData(compressionQuality: 0.8)
    }
}

struct BoardGameGeekCatalog {
    let logo: UIImage?
    let search: @Sendable (String) async throws -> [BoardGameGeekMatch]

    @MainActor static func configured() -> Self? {
        #if DEBUG && targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        if environment["TABLETOP_LEDGER_TEST_JOURNAL"] != nil {
            return environment["TABLETOP_LEDGER_TEST_CATALOG"] == "1" ? UITestCatalog.stub() : nil
        }
        #endif
        // Live results require a configured proxy and the official bundled attribution.
        guard let endpoint = Bundle.main.object(forInfoDictionaryKey: "BoardGameGeekSearchURL") as? String,
              let client = BoardGameGeekClient(endpoint: endpoint),
              let logo = UIImage(named: "PoweredByBGG") else { return nil }
        return Self(logo: logo, search: { try await client.search($0) })
    }
}

private struct BoardGameGeekCatalogKey: EnvironmentKey {
    static let defaultValue: BoardGameGeekCatalog? = nil
}

extension EnvironmentValues {
    var boardGameGeekCatalog: BoardGameGeekCatalog? {
        get { self[BoardGameGeekCatalogKey.self] }
        set { self[BoardGameGeekCatalogKey.self] = newValue }
    }
}

private struct BoardGameGeekSuggestions: View {
    private enum Phase {
        case searching, results([BoardGameGeekMatch]), empty, unavailable
    }

    let catalog: BoardGameGeekCatalog
    let query: String
    let select: (BoardGameGeekMatch) -> Void
    @State private var phase = Phase.searching

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("BoardGameGeek", systemImage: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .accessibilityAddTraits(.isHeader)

            panel
                .background(.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Theme.ink.opacity(0.16))
                        .allowsHitTesting(false)
                }

            Link(destination: URL(string: "https://boardgamegeek.com")!) {
                Group {
                    if let logo = catalog.logo {
                        Image(uiImage: logo)
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 164, maxHeight: 44)
                    } else {
                        Text("Powered by BGG").font(.footnote)
                    }
                }
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.forest)
            .accessibilityLabel("Powered by BoardGameGeek")
        }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(350))
                let matches = try await catalog.search(query)
                try Task.checkCancellation()
                phase = matches.isEmpty ? .empty : .results(matches)
            } catch {
                if !Task.isCancelled { phase = .unavailable }
            }
        }
    }

    @ViewBuilder private var panel: some View {
        switch phase {
        case .searching:
            ProgressView { Text("Searching BoardGameGeek…") }
                .font(.subheadline)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("boardgamegeek-searching")
        case .empty:
            status("No BoardGameGeek matches")
        case .unavailable:
            status("BoardGameGeek is unavailable")
        case .results(let matches):
            VStack(spacing: 0) {
                ForEach(matches) { match in
                    if match.id != matches.first?.id {
                        Divider().padding(.horizontal, 12)
                    }
                    resultRow(match)
                }
            }
        }
    }

    private func status(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(Theme.ink.opacity(0.75))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func resultRow(_ match: BoardGameGeekMatch) -> some View {
        Button { select(match) } label: {
            HStack(spacing: 10) {
                Text(verbatim: match.title)
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let year = match.year {
                    Text(verbatim: String(year))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.ink.opacity(0.75))
                        .fixedSize()
                }
                Image(systemName: "arrow.up.left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: match.year.map { "\(match.title), \($0)" } ?? match.title))
        .accessibilityIdentifier("boardgamegeek-result-\(match.id)")
    }
}

private struct ScoreCategoriesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var session: GameSession
    @State private var newCategoryName = ""
    @State private var categoryToRemove: ScoreCategory?

    var body: some View {
        NavigationStack {
            List {
                ForEach($session.scoreCategories) { $category in
                    HStack {
                        TextField("Category name", text: $category.name)
                            .textInputAutocapitalization(.words)
                        Button(role: .destructive) { categoryToRemove = category } label: {
                            Image(systemName: "minus.circle.fill")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(trimmed(category.name).isEmpty ? Text("Remove unnamed category") : Text("Remove \(category.name)"))
                    }
                }
                HStack {
                    TextField("New category name", text: $newCategoryName)
                        .textInputAutocapitalization(.words)
                        .onSubmit(addCategory)
                    Button("Add", action: addCategory)
                        .frame(minHeight: 44)
                        .buttonStyle(.borderless)
                        .disabled(trimmed(newCategoryName).isEmpty)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.cream)
            .navigationTitle("Score categories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        for index in session.scoreCategories.indices {
                            session.scoreCategories[index].name = trimmed(session.scoreCategories[index].name)
                        }
                        dismiss()
                    }
                    .disabled(session.scoreCategories.contains { trimmed($0.name).isEmpty })
                }
            }
            .alert("Remove category?", isPresented: Binding(
                get: { categoryToRemove != nil },
                set: { if !$0 { categoryToRemove = nil } }
            ), presenting: categoryToRemove) { category in
                Button("Remove category", role: .destructive) { session.removeScoreCategory(category.id) }
                Button("Cancel", role: .cancel) {}
            } message: { category in
                if trimmed(category.name).isEmpty {
                    Text("This removes the unnamed category and its subtotals for every player.")
                } else {
                    Text("This removes \(trimmed(category.name)) and its subtotals for every player.")
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func trimmed(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func addCategory() {
        let name = trimmed(newCategoryName)
        guard !name.isEmpty else { return }
        session.scoreCategories.append(ScoreCategory(name: name))
        newCategoryName = ""
    }
}

struct GameTitleSuggestions: View {
    let heading: LocalizedStringKey
    let titles: [String]
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(heading, systemImage: "clock")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 2)
            SuggestionFlow {
                ForEach(titles, id: \.self) { title in
                    Button { select(title) } label: {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .background(Theme.sage, in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: title))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SuggestionFlow: Layout {
    private let spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(availableWidth: proposal.width ?? .infinity, for: subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(availableWidth: bounds.width, for: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(availableWidth: CGFloat, for subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        return subviews.map { view in
            let width = min(availableWidth, view.sizeThatFits(.unspecified).width)
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0 && x + size.width > availableWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            return frame
        }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    var completion: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController { let picker = UIImagePickerController(); picker.sourceType = .camera; picker.delegate = context.coordinator; return picker }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var completion: (UIImage?) -> Void
        init(completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) { completion(info[.originalImage] as? UIImage) }
    }
}
