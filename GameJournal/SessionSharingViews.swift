import SwiftUI

struct OwnerSessionSharingRow: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(JournalStore.self) private var journal
    @State private var managingPhotos = false
    let session: GameSession
    let invite: (_ suggestion: OwnerConnection.Invitation?) -> Void

    var body: some View {
        let sessionID = session.id
        let connected = sharing?.connectionsByPlayer ?? [:]
        let suggestions = session.entries.compactMap { connected[$0.playerID]?.invitation(in: session) }
        if let share = sharing?.owned[sessionID] {
            VStack(spacing: share.group == nil ? 16 : 10) {
                if share.group != nil {
                    NavigationLink {
                        GroupInvitationView(sessionID: sessionID, includePhotos: share.includesPhotos)
                    } label: {
                        SessionSharingRow(title: Text("Player suggestions"), detail: Text("Manage access and invitations"),
                                          icon: "person.2.badge.plus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("manage-group-invitations")
                } else {
                    SessionSharingControlsButton(sessionID: sessionID) {
                        SessionSharingRow(title: Text("Manage access"), detail: Text("Private, read-only access"), icon: "person.badge.plus")
                    }
                    .accessibilityIdentifier("manage-session-access")
                }
                if !session.photos.isEmpty || share.includesPhotos {
                    Button { managingPhotos = true } label: {
                        SessionSharingRow(title: Text("Photo sharing"), detail: photoStatus(share), icon: "photo.stack")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("manage-session-photos")
                    .sheet(isPresented: $managingPhotos) {
                        ManageSessionPhotos(session: session, share: share)
                    }
                }
                if let sharing { OwnerConnectionPrompt(sharing: sharing, session: session) }
            }
        } else if !suggestions.isEmpty {
            VStack(spacing: 10) {
                ForEach(suggestions, id: \.playerID) { suggestion in
                    Button { invite(suggestion) } label: {
                        SessionSharingRow(title: Text("Invite \(journal.playerLabel(suggestion.playerID))"),
                                          detail: Text("Review a read-only invitation"), icon: "person.badge.plus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("invite-connected-player")
                }
            }
        } else {
            Button { invite(nil) } label: {
                SessionSharingRow(title: Text("Invite to session"), detail: Text("Private, read-only access"), icon: "person.badge.plus")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("invite-to-session")
        }
    }

    private func photoStatus(_ share: OwnedSessionShare) -> Text {
        guard let count = share.photoCount else { return Text("Off · Photos stay private") }
        if count == 0 { return Text("On · Future photos included") }
        return count == 1 ? Text("On · 1 photo") : Text("On · All \(count) photos")
    }
}

struct ShareNameSheet: View {
    @Environment(JournalStore.self) private var journal
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing = false
    @State private var name = ""
    @State private var saveFailed = false
    @FocusState private var nameFocused: Bool
    let continueToPreview: () -> Void

    private var cleanName: String { PlayerSearch.trimmedName(name) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    if editing {
                        Button {
                            nameFocused = false
                            editing = false
                        } label: {
                            circleIcon("chevron.backward")
                        }
                        .accessibilityLabel("Back")
                    } else {
                        Image(systemName: "person.text.rectangle")
                            .font(.system(size: 25, weight: .semibold))
                            .frame(width: 52, height: 52)
                            .background(Theme.sage, in: .rect(cornerRadius: 16))
                            .accessibilityHidden(true)
                    }
                    Spacer()
                    Button { dismiss() } label: { circleIcon("xmark") }
                        .accessibilityLabel("Cancel")
                        .accessibilityIdentifier("cancel-share-name")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(editing ? "Edit display name" : "Your name on recaps")
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(editing
                         ? "This updates your profile and the name shown in all your sessions."
                         : "Other players might think “Me” means them. Pick a name they’ll recognize.")
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if editing {
                    TextField("Name or nickname", text: $name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 54)
                        .background(.white.opacity(0.85), in: .rect(cornerRadius: 14))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(Theme.forest.opacity(nameFocused ? 0.8 : 0.25), lineWidth: 2)
                        }
                        .focused($nameFocused)
                        .onAppear { nameFocused = true }
                        .submitLabel(.done)
                        .accessibilityIdentifier("share-display-name")
                    Button(action: save) {
                        Text("Save and preview").modifier(PrimaryButton())
                    }
                    .disabled(cleanName.isEmpty)
                    .opacity(cleanName.isEmpty ? 0.5 : 1)
                } else {
                    VStack(spacing: 8) {
                        Button { editing = true } label: {
                            Text("Change name").modifier(PrimaryButton())
                        }
                        Button(action: continueToPreview) {
                            Text("Continue without changing")
                                .font(.headline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .contentShape(.rect)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Theme.forest)
        .buttonStyle(.plain)
        .presentationBackground(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Theme.sheetCornerRadius)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(editing ? 341 : 321)])
        .alert("Couldn’t save your name", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your name hasn’t changed. Please try again.")
        }
    }

    private func circleIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.headline)
            .frame(width: 44, height: 44)
            .background(.white.opacity(0.68), in: Circle())
    }

    private func save() {
        guard !cleanName.isEmpty else { return }
        do {
            try journal.renameMe(cleanName)
            continueToPreview()
        } catch {
            saveFailed = true
        }
    }
}

struct InviteToSessionView: View {
    @Environment(JournalStore.self) private var journal
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dismiss) private var dismiss
    @State private var nomination: SessionShareDraft.Nomination?
    @State private var includePhotos = false
    @State private var choosingAnother = false
    @State private var invitingGroup = false
    let sessionID: UUID
    let suggestion: OwnerConnection.Invitation?

    init(sessionID: UUID, suggestion: OwnerConnection.Invitation? = nil) {
        self.sessionID = sessionID
        self.suggestion = suggestion
        // Seed only once so View only stays selected across preview updates.
        _nomination = State(initialValue: suggestion?.newNomination())
    }

    private var recipient: OwnerConnection? {
        guard !choosingAnother, let suggestion else { return nil }
        return sharing?.connectionsByPlayer[suggestion.playerID]
    }

    @ViewBuilder var body: some View {
        if invitingGroup {
            // Keep the published group on the same navigation level as the
            // preview. Back then returns directly to the saved session.
            let composing = sharing?.owned[sessionID] == nil
            GroupInvitationView(sessionID: sessionID, includePhotos: includePhotos)
                .navigationBarBackButtonHidden(composing)
                .toolbar {
                    if composing {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Back", systemImage: "chevron.left") { invitingGroup = false }
                        }
                    }
                }
        } else {
            invitation
        }
    }

    private var invitation: some View {
        Group {
            if let session = journal.data.sessions.first(where: { $0.id == sessionID }) {
                let draft = SessionShareDraft(session: session, journal: journal, nomination: nomination,
                                              includePhotos: includePhotos)
                if let suggestion, !choosingAnother, recipient?.invitation(in: session) != suggestion {
                    ContentUnavailableView("Connection unavailable", systemImage: "link.badge.plus",
                                           description: Text("Go back and review the latest players and connections."))
                } else {
                    preview(session, draft: draft)
                        .onChange(of: session.photos.isEmpty) { _, empty in
                            if empty { includePhotos = false }
                        }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
            }
        }
        .background(Theme.cream)
        .navigationTitle("Invite to session")
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: sharing?.owned[sessionID], initial: true) { _, share in
            if share != nil { dismiss() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(Theme.cream, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private func preview(_ session: GameSession, draft: SessionShareDraft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    if let recipient {
                        Label("Invite \(journal.playerLabel(recipient.playerID))", systemImage: "link")
                            .font(.headline).foregroundStyle(Theme.forest)
                            .accessibilityIdentifier("review-connected-invite")
                        Text("Only this connected iCloud account can accept. Create the invitation, then choose how to send its link.")
                            .font(.subheadline).foregroundStyle(Theme.ink)
                        Button("Choose someone else") {
                            choosingAnother = true
                            nomination = nil
                        }
                        .frame(minHeight: 44)
                    }
                    Text("What they’ll see")
                        .font(.title2.bold())
                        .foregroundStyle(Theme.forest)
                        .accessibilityAddTraits(.isHeader)
                    SharedRecapCard(recap: draft.recap)
                }
                if !session.photos.isEmpty {
                    GalleryShareOption(photos: session.photos, includePhotos: $includePhotos)
                }
                if session.entries.contains(where: { $0.playerID != journal.me.id }) {
                    playerSelection(session, draft: draft)
                }
                if typeSize.isAccessibilitySize { accessNotice(for: draft) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                if !typeSize.isAccessibilitySize { accessNotice(for: draft) }
                SessionSharingControlsButton(sessionID: sessionID, draft: draft, recipient: recipient) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.plus").accessibilityHidden(true)
                        Text(recipient == nil ? "Choose how to invite" : "Create private invitation")
                    }
                    .modifier(PrimaryButton())
                }
                // Cancel a slow presentation if either invitation option changes while iCloud opens.
                .id(recipient?.requestID)
                .id(draft.source.nomination?.id)
                .id(draft.gallery != nil)
                .accessibilityIdentifier("choose-how-to-invite")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Theme.cream)
            .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
        }
    }

    private func playerSelection(_ session: GameSession, draft: SessionShareDraft) -> some View {
        let selection = draft.nominatedRow
        return VStack(alignment: .leading, spacing: 8) {
            Text("Player suggestions").font(.headline).foregroundStyle(Theme.forest)
            Menu {
                Button("View only", systemImage: "eye") { nomination = nil }
                ForEach(session.entries.indices, id: \.self) { index in
                    let entry = session.entries[index]
                    if entry.playerID != journal.me.id && (recipient == nil || entry.playerID == recipient?.playerID) {
                        Button {
                            nomination = .init(id: UUID(), entryID: entry.id, playerID: entry.playerID)
                        } label: {
                            Text(draft.recap.playerLabel(at: index))
                        }
                        .accessibilityIdentifier("invite-player-\(index)")
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: selection == nil ? "eye" : "person.crop.circle").accessibilityHidden(true)
                    if let selection {
                        Text(draft.recap.playerLabel(at: selection))
                    } else {
                        Text("View only")
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                }
                .font(.body.weight(.medium))
                .multilineTextAlignment(.leading)
                .foregroundStyle(Theme.forest)
                .padding(14)
                .background(.white.opacity(0.76), in: .rect(cornerRadius: 14))
            }
            .accessibilityIdentifier("invite-player")
            if selection == nil {
                Text(recipient == nil
                     ? "Choose a player to let one guest confirm they played and count this session in their stats. After they accept, you can ask to connect for future invites."
                     : "Choose this player to let them confirm they played and count this session in their stats.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if recipient == nil {
                Button { invitingGroup = true } label: {
                    HStack {
                        Label("Suggest players for a group", systemImage: "person.2.badge.plus")
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("invite-group")
            }
        }
    }

    private func accessNotice(for draft: SessionShareDraft) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock")
                .font(.headline)
                .foregroundStyle(Theme.forest)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Private, read-only access").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.forest)
                Group {
                    if draft.source.nomination != nil {
                        Text(recipient == nil
                             ? "Invite one person to confirm they played. Use the group option to suggest different players."
                             : "Invite this player to confirm they played.")
                    }
                    if draft.gallery != nil {
                        Text("Notes stay private. Invitees can keep screenshots and copies outside the app.")
                    } else if draft.source.nomination != nil {
                        Text("Notes and photos stay private.")
                    } else {
                        Text("Only invitees can view the recap. Notes and photos stay private.")
                    }
                }
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
    }
}

private struct SessionSharingControlsButton<Content: View>: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @State private var presenter = SharePresenter()
    @State private var opening = false
    @State private var confirming = false
    @Environment(JournalStore.self) private var journal
    let sessionID: UUID
    var draft: SessionShareDraft? = nil
    var recipient: OwnerConnection?
    @ViewBuilder let label: () -> Content

    var body: some View {
        Button {
            if recipient == nil { opening = true }
            else { confirming = true }
        } label: { label() }
            .buttonStyle(.plain)
            .alert("Create private invitation?", isPresented: $confirming, presenting: recipient) { _ in
                Button("Cancel", role: .cancel) {}
                Button("Create invitation") { opening = true }
            } message: { link in
                Text("Invite \(journal.playerLabel(link.playerID)) to view this session? The invitation will remain active even if you cancel sending the link. You can revoke it in Manage access.")
            }
            .disabled(opening)
            .overlay(alignment: .trailing) {
                if opening { ProgressView().padding(.trailing, 16).accessibilityLabel("Opening iCloud sharing") }
            }
            .background(SharePresentationAnchor(presenter: presenter))
            .task(id: opening) {
                guard opening, let sharing else { return }
                defer { opening = false }
                do {
                    let controller = try await sharing.controls(for: sessionID, draft: draft, recipient: recipient)
                    try Task.checkCancellation()
                    presenter.present(controller)
                } catch where !Task.isCancelled {
                    sharing.reportOwnerError(error)
                } catch { }
            }
    }
}

struct SessionSharingRow: View {
    let title: Text
    var detail: Text? = nil
    let icon: String?
    var emphasizedIcon = false

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(emphasizedIcon ? .white : Theme.forest)
                    .frame(width: 38, height: 38)
                    .background(emphasizedIcon ? Theme.forest : Theme.sage, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline).foregroundStyle(Theme.forest)
                if let detail { detail.font(.subheadline).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .accessibilityHidden(true)
        }
        .padding(14)
        .background(.white.opacity(0.64), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Theme.forest.opacity(0.10))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct SharedRecapCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let recap: SharedSessionRecap
    var linking: RecapLinkControls?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                Text(recap.game)
                    .font(.title.bold())
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("shared-game")
                SharingLabel(recap.dateLabel, icon: "calendar")
                    .font(.subheadline)
                    .foregroundStyle(Theme.sage)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, linking == nil ? 16 : 20)
            .background(Theme.forest, in: .rect(cornerRadius: linking == nil ? 0 : 20))

            VStack(alignment: .leading, spacing: linking == nil ? 9 : 10) {
                Text("Players & scores").font(.headline).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
                ForEach(recap.players.indices, id: \.self) { index in
                    if index > 0 { Divider().accessibilityHidden(true) }
                    if let linking {
                        linkedScoreRow(recap.players[index], at: index, linking: linking)
                    } else {
                        scoreRow(recap.players[index], at: index)
                            .accessibilityIdentifier("shared-score-row-\(index)")
                    }
                }
                if recap.winnerCount == 0 { Text("No winner recorded").font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, linking == nil ? 20 : 18)
            .padding(.vertical, linking == nil ? 16 : 18)
        }
        .background(.white.opacity(0.76))
        .clipShape(.rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.13))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func linkedScoreRow(_ player: SharedSessionRecap.PlayerScore, at row: Int,
                                linking: RecapLinkControls) -> some View {
        let name = HStack(spacing: 10) {
            Text("\(row + 1)").font(.footnote.monospacedDigit()).foregroundStyle(Theme.ink.opacity(0.75))
            playerName(player, at: row)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shared-score-row-\(row)")
        let control = linking.control(row: row, player: player)
        return ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    name.fixedSize()
                    Spacer(minLength: 0)
                    control.fixedSize()
                    score(player).frame(minWidth: 34, alignment: .trailing).fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    name
                    Spacer(minLength: 4)
                    score(player)
                }
                control
            }
        }
        .frame(minHeight: 44)
    }

    private func scoreRow(_ player: SharedSessionRecap.PlayerScore, at index: Int) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        return layout {
            playerName(player, at: index).frame(maxWidth: .infinity, alignment: .leading)
            score(player).frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func playerName(_ player: SharedSessionRecap.PlayerScore, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(linking == nil ? "\(index + 1). \(player.displayName)" : player.displayName)
                .font(.body.weight(.medium)).foregroundStyle(Theme.ink)
            if player.isWinner {
                SharingLabel(recap.winnerCount > 1 ? String(localized: "Co-winner") : String(localized: "Winner"), icon: "trophy.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(red: 0.45, green: 0.30, blue: 0.10))
            }
            if recap.proposal?.row == index, linking?.counted != true {
                SharingLabel(String(localized: "Suggested for you"), icon: "person.crop.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.forest)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func score(_ player: SharedSessionRecap.PlayerScore) -> some View {
        Text(player.score ?? String(localized: "No score"))
            .font(player.score == nil ? .caption : .title3.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(player.score == nil ? Theme.ink.opacity(0.72) : Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SharingLabel: View {
    let title: String
    let icon: String

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title)
        }
    }
}

struct SharedSessionBadge: View {
    var body: some View {
        Label("Shared", systemImage: "eye")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Theme.sage, in: Capsule())
            .accessibilityLabel("Shared, read-only")
    }
}

struct ReceivedSessionView: View {
    @Environment(JournalStore.self) private var journal
    @State private var editingLink: SharedPlayerLinkView.Target?
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var removing = false
    @State private var confirmsRemoval = false
    @State private var removalFailed = false
    let id: String

    var body: some View {
        Group {
            if let sharing, let session = sharing.received.first(where: { $0.id == id }) {
                let participation = sharing.participation(for: session, calendar: calendar)
                let counted = participation?.isCounted == true
                let links = sharing.playerLinks(for: session)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SharingLabel(String(localized: "Read-only session"), icon: "eye")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.forest)
                        SharedRecapCard(recap: session.recap, linking: RecapLinkControls(
                            links: links, roster: journal.data.players, counted: counted
                        ) { row in
                            editingLink = .init(session: session, row: row, previous: links.players[row])
                        })
                        if let link = sharing.guestConnections[id], !link.accepted, !sharing.offline {
                            GuestConnectionPrompt(sharing: sharing, link: link)
                        }
                        if let participation {
                            ParticipationCard(participation: participation, sharing: sharing)
                                .id(participation.proposal.id)
                        }
                        if !links.keys.isEmpty {
                            Label {
                                if counted {
                                    Text("Only you can see your links. Each linked player counts once in Most played with.")
                                } else {
                                    Text("Your links are private. View-only sessions don’t count in your stats.")
                                }
                            } icon: {
                                Image(systemName: "lock").foregroundStyle(Theme.forest)
                            }
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink.opacity(0.75))
                            .padding(.horizontal, 4)
                        } else if session.recap.rowIDs == nil {
                            Text("Player links will be available when the owner refreshes this recap in an updated app.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let gallery = sharing.galleries[id] {
                            ReceivedGalleryView(gallery: gallery, offline: sharing.offline)
                                .padding(.top, 6)
                                .task(id: gallery.attempt) { await sharing.loadPhotos(for: id) }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 20)
                }
                .sheet(item: $editingLink) { target in
                    SharedPlayerLinkView(target: target, sharing: sharing)
                }
                .onChange(of: session) { _, _ in editingLink = nil }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Shared session actions", systemImage: "ellipsis") {
                            Button("Remove from my view", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
                        }
                        .disabled(removing)
                        .accessibilityIdentifier("shared-session-actions")
                    }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "eye.slash")
            }
        }
        .background(Theme.cream)
        .navigationTitle("Shared session")
        .toolbar(UIDevice.current.userInterfaceIdiom == .pad ? .visible : .hidden, for: .tabBar)
        .onChange(of: sharing?.receivedIDs.contains(id), initial: true) { _, available in
            if available == false { dismiss() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .alert("Remove shared session?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) {
                removing = true
                Task {
                    defer { removing = false }
                    do { try await sharing?.removeFromView(id) }
                    catch { removalFailed = true }
                }
            }
        } message: {
            Text("This hides the recap on this device and stops counting it in your stats. Your logged sessions and the owner’s session stay unchanged.")
        }
        .alert("Couldn’t remove shared session", isPresented: $removalFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check your connection and try again.")
        }
    }
}

private struct ParticipationCard: View {
    @Environment(\.calendar) private var calendar
    let participation: SharedParticipation
    let sharing: SessionSharing
    @State private var reviewing = false
    @State private var duplicate: SharedParticipation?
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if participation.isCounted {
                Label("Counted in your stats", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                Text("You played as \(participation.player.displayName) (player \(participation.proposal.row + 1)). Your stats follow the owner’s updates.")
                    .font(.subheadline)
                statsAction("Stop counting in my stats", icon: "minus.circle",
                            hint: "You can still view this recap.", identifier: "stop-counting") {
                    save(participation, include: false)
                }
            } else if participation.choice?.included == false && !reviewing {
                Label("View only", systemImage: "eye").font(.headline)
                Text("This session doesn’t count in your stats.").font(.subheadline)
                statsAction("Review suggested player", icon: "person.text.rectangle",
                            hint: "Your stats won’t change until you confirm.", identifier: "review-player") {
                    reviewing = true
                }
            } else {
                Text("Did you play as \(participation.player.displayName)?")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                let row = participation.proposal.row + 1
                let score = participation.player.score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
                Text("Player \(row) · \(score) · \(participation.play.resultLabel)")
                    .font(.subheadline.weight(.medium))
                Text("Your stats won’t change unless you confirm. Your choice stays private.")
                    .font(.subheadline)
                if !participation.matches.isEmpty {
                    Label("You logged the same game that day.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold))
                }
                Button {
                    if participation.matches.isEmpty { save(participation, include: true) }
                    else { duplicate = participation }
                } label: {
                    Text("Count in my stats").modifier(PrimaryButton())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("count-shared-session")
                Button("Keep view only") { save(participation, include: false) }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("decline-participation")
            }
            if saving { ProgressView("Saving…") }
        }
        .disabled(saving)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.forest)
        .padding(16)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
        .alert("Already logged this game?", isPresented: Binding(
            get: { duplicate != nil }, set: { if !$0 { duplicate = nil } }
        ), presenting: duplicate) { snapshot in
            Button("Count both") { save(snapshot, include: true) }
            Button("Keep view only", role: .cancel) { save(snapshot, include: false) }
        } message: { snapshot in
            Text("You logged \(snapshot.play.game) on the same day. Count both only if these were separate plays. Your logged session stays unchanged.")
        }
        .alert("Couldn’t save your choice", isPresented: $failed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check the latest recap and your connection, then try again.")
        }
    }

    private func statsAction(_ title: LocalizedStringKey, icon: String, hint: LocalizedStringKey,
                             identifier: String, action: @escaping () -> Void) -> some View {
        let accent = participation.isCounted ? Color(red: 0.65, green: 0.15, blue: 0.16) : Theme.forest
        let fill = participation.isCounted ? Color(red: 1, green: 0.95, blue: 0.93) : Color.white.opacity(0.35)
        let shape = RoundedRectangle(cornerRadius: 14)

        return VStack(spacing: 8) {
            Button(action: action) {
                // An inline symbol lets each line of the title center independently as it wraps.
                Text("\(Image(systemName: icon))  \(Text(title))")
                    .font(.headline)
                    .foregroundStyle(accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(fill, in: shape)
                    .overlay { shape.strokeBorder(accent, lineWidth: 1.5) }
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
            Text(hint)
                .font(.footnote)
                .foregroundStyle(Theme.ink.opacity(0.8))
                .accessibilityHidden(true)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 4)
    }

    private func save(_ snapshot: SharedParticipation, include: Bool) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await sharing.decide(snapshot, include: include, calendar: calendar)
                reviewing = false
            } catch {
                failed = true
            }
        }
    }
}
