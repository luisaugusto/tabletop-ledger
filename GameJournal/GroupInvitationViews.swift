import Contacts
import SwiftUI

extension SharedSessionRecap {
    func playerLabel(at row: Int) -> String {
        let player = players[row]
        let score = player.score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
        return "\(row + 1). \(player.displayName) · \(score)"
    }
}

struct GroupInvitationView: View {
    @Environment(JournalStore.self) private var journal
    @Environment(SessionSharing.self) private var sharing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft = InvitationGroup()
    @State private var adding = false
    @State private var editing: InvitationGroup.Guest?
    @State private var confirming = false
    @State private var delivering = false
    // Keep sender actions across sheet presentations, separate from the saved group.
    @State private var linkActions: [UUID: InvitationLinkAction] = [:]
    @State private var saving = false
    @State private var refreshing = false
    @State private var errorMessage: String?

    let sessionID: UUID
    let includePhotos: Bool

    private var existing: OwnedSessionShare? { sharing.owned[sessionID] }
    private var group: InvitationGroup { existing?.group ?? draft }

    var body: some View {
        Group {
            if let session = journal.data.sessions.first(where: { $0.id == sessionID }) {
                content(session, recap: SharedSessionRecap(session: session, playerName: journal.name))
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
            }
        }
        .background(Theme.cream)
        .navigationTitle(existing == nil ? "Invite a group" : "Player suggestions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(Theme.cream, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if existing?.group != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refresh() }
                    } label: {
                        if refreshing { ProgressView() }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .accessibilityLabel("Refresh invitation statuses")
                    .accessibilityIdentifier("refresh-invitation-statuses")
                    .disabled(refreshing || saving)
                }
            }
        }
        .task { await refresh() }
        .onChange(of: existing?.settings) { previous, current in
            editing = nil
            adding = false
            confirming = false
            if (previous != nil && current == nil) || (current != nil && current?.group == nil) {
                dismiss()
            }
        }
        .alert("Couldn’t update invitations", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") {} } message: { Text(errorMessage ?? "") }
    }

    private func refresh() async {
        guard existing?.group != nil, !saving, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await sharing.refresh()
    }

    private func content(_ session: GameSession, recap: SharedSessionRecap) -> some View {
        let statuses = sharing.invitationStatuses(for: sessionID)
        let recipients = ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GroupSessionHeader(recap: recap)
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Recipients").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { adding = true } label: {
                            Label("Add", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Theme.sage, in: Capsule())
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("add-group-guest")
                    }
                    if existing == nil {
                        Text("Guests start as viewers. Tap one to suggest a player.")
                            .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                    } else if group.guests.contains(where: { statuses[$0.id] == nil }) {
                        Label("Couldn’t verify every invitation status.", systemImage: "info.circle")
                            .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.76))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("invitation-status-unavailable")
                    }
                    if group.guests.isEmpty {
                        Button { adding = true } label: {
                            SessionSharingRow(title: Text("Add a recipient"), detail: Text("Use their Apple Account email"),
                                              icon: "envelope")
                        }
                        .buttonStyle(.plain)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(group.guests.enumerated()), id: \.element.id) { index, guest in
                                if index > 0 {
                                    Divider().padding(.leading, typeSize.isAccessibilitySize ? 16 : 70)
                                }
                                Button { editing = guest } label: {
                                    GuestRow(guest: guest, row: guest.row(in: session), recap: recap,
                                             status: statuses[guest.id])
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("group-guest-\(index)")
                            }
                        }
                        .modifier(InvitationPanel())
                    }
                }
                GroupNotice(icon: "lock", title: "Private, read-only access",
                            message: existing == nil
                                ? "Guests see only their own suggestion and decide if the play counts."
                                : "Guests see only their own suggestion. Accepting an invitation doesn’t count the play in their stats.")
                if existing?.includesPhotos ?? includePhotos {
                    Label("Guests can see all current and future session photos.", systemImage: "photo.stack")
                        .font(.subheadline)
                }
            }
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        return Group {
            if existing?.group != nil {
                recipients
                    .scrollBounceBehavior(.always, axes: .vertical)
                    .refreshable { await refresh() }
            } else {
                recipients
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                Text(existing == nil ? "You’ll send a separate invitation to each guest." : "Send each guest their own private link.")
                    .font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
                Button {
                    if existing == nil { confirming = true } else { delivering = true }
                } label: {
                    HStack {
                        if saving { ProgressView().tint(.white) }
                        Text(existing == nil ? "Continue to invitations" : "Send invitations")
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                    .modifier(PrimaryButton())
                    .opacity(group.guests.isEmpty ? 0.5 : 1)
                }
                .disabled(group.guests.isEmpty)
                .buttonStyle(.plain)
                .accessibilityIdentifier("group-invitations")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(Theme.cream)
            .overlay(alignment: .top) { Divider() }
        }
        .disabled(saving)
        .onChange(of: session.entries) { _, _ in
            editing = nil
            confirming = false
            draft.reconcile(session: session, ownerID: journal.me.id)
        }
        .alert("Create private invitations?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Create invitations") { save(group, session: session, showInvitations: true) }
        } message: {
            Text("iCloud will grant access. Guests with Inbox set up may see the invitation right away. You can also send private links.")
        }
        .sheet(isPresented: $adding) {
            AddGroupGuest(group: group, managing: existing != nil, sharingPhotos: existing?.includesPhotos == true) { updated in
                adding = false
                apply(updated, session: session)
            }
        }
        .sheet(item: $editing) { guest in
            PlayerSuggestionSheet(guest: guest, group: group, session: session, recap: recap,
                                  ownerID: journal.me.id, managing: existing != nil) { updated in
                editing = nil
                apply(updated, session: session)
            }
        }
        .sheet(isPresented: $delivering, onDismiss: { Task { await refresh() } }) {
            InvitationDelivery(sessionID: sessionID, linkActions: $linkActions)
        }
    }

    private func apply(_ updated: InvitationGroup, session: GameSession) {
        if existing == nil { draft = updated }
        else { save(updated, session: session) }
    }

    private func save(_ updated: InvitationGroup, session: GameSession, showInvitations: Bool = false) {
        let expected = existing
        saving = true
        Task {
            defer { saving = false }
            do {
                try await sharing.saveGroup(updated, replacing: expected, session: session, includePhotos: includePhotos)
                delivering = showInvitations
            } catch let problem as InvitationGroup.Problem {
                errorMessage = problem.localizedDescription
            } catch {
                errorMessage = "Check your iCloud account, connection and latest sharing settings, then try again."
            }
        }
    }
}

private struct GroupSessionHeader: View {
    let recap: SharedSessionRecap

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(recap.game).font(.title.bold()).foregroundStyle(.white)
            Label(recap.dateLabel, systemImage: "calendar").font(.subheadline).foregroundStyle(Theme.sage)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(alignment: .trailing) {
            ZStack {
                ForEach(0..<3) { index in
                    RoundedRectangle(cornerRadius: 22)
                        .stroke(Theme.sage.opacity(0.18))
                        .frame(width: 110, height: 110)
                        .rotationEffect(.degrees(35))
                        .offset(x: CGFloat(index * 24))
                }
            }
            .accessibilityHidden(true)
        }
        .background(Theme.forest)
        .clipShape(.rect(cornerRadius: 20))
    }
}

private struct InvitationPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.white.opacity(0.76))
            .clipShape(.rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.10)).allowsHitTesting(false) }
    }
}

private struct GroupNotice: View {
    let icon: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.headline).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.semibold)
                Text(message).foregroundStyle(Theme.ink)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(Theme.forest)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
    }
}

private struct InvitationBadge: View {
    let status: InvitationStatus

    var body: some View {
        let accepted = status == .accepted
        // Reserve the wider label at the current text size so acceptance
        // never pushes the address or the badge onto a different line.
        ZStack {
            label(accepted ? .pending : .accepted).hidden()
            label(status)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(accepted ? Theme.forest : Color(red: 0.45, green: 0.30, blue: 0.10))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(accepted ? Theme.sage.opacity(0.76) : Theme.gold.opacity(0.16), in: Capsule())
    }

    private func label(_ value: InvitationStatus) -> some View {
        let accepted = value == .accepted
        return HStack(spacing: 4) {
            Image(systemName: accepted ? "checkmark.circle.fill" : "clock")
                .accessibilityHidden(true)
            Text(accepted ? "Accepted" : "Pending")
        }
    }
}

private struct GuestRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let guest: InvitationGroup.Guest
    let row: Int?
    let recap: SharedSessionRecap
    let status: InvitationStatus?

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Prefer breaking a long address before the domain. VoiceOver
            // should read the original address without the soft break.
            Text(verbatim: guest.email.replacingOccurrences(of: "@", with: "\u{200B}@"))
                .font(.headline).foregroundStyle(Theme.ink)
                .accessibilityLabel(Text(verbatim: guest.email))
            Text(row.map(recap.playerLabel(at:)) ?? String(localized: "View only"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(row == nil ? Theme.ink.opacity(0.72) : Theme.forest)
        }
    }

    var body: some View {
        let winner = row.map { recap.players[$0].isWinner } == true
        HStack(spacing: 8) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: winner ? "trophy.fill" : row == nil ? "eye" : "person.crop.circle")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(winner ? Color(red: 0.45, green: 0.30, blue: 0.10) : Theme.forest)
                    .frame(width: 42, height: 42)
                    .background(winner ? Theme.gold.opacity(0.18) : Theme.sage.opacity(row == nil ? 0.5 : 0.9),
                                in: .rect(cornerRadius: 13))
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                if let status, typeSize < .xxLarge {
                    HStack(spacing: 8) {
                        details.fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                        InvitationBadge(status: status).fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    details
                    if let status { InvitationBadge(status: status) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            Image(systemName: "chevron.right").font(.caption.bold()).opacity(0.65).accessibilityHidden(true)
        }
        .padding(16)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct AddGroupGuest: View {
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var problem: String?
    let group: InvitationGroup
    let managing: Bool
    let sharingPhotos: Bool
    let add: (InvitationGroup) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Apple Account email")
                        .font(.headline)
                        .foregroundStyle(Theme.forest)
                        .accessibilityHidden(true)
                    RecipientEmailField(email: $email)
                    if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.rust) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "eye").foregroundStyle(Theme.forest).frame(width: 21).accessibilityHidden(true)
                        guidance.foregroundStyle(Theme.ink.opacity(0.78))
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .background(Theme.cream)
            .navigationTitle("Add a recipient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        var updated = group
                        do {
                            try updated.add(email)
                            add(updated)
                        } catch { problem = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(InvitationGroup.validatedEmail(email) == nil)
                    .accessibilityIdentifier("save-group-guest")
                }
            }
            .onChange(of: email) { problem = nil }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var guidance: Text {
        if sharingPhotos {
            return Text("Adding this guest grants view-only access to the recap and all current and future session photos. The invitation may appear in their Inbox right away.")
        }
        if managing {
            return Text("Tap Add to grant view-only access. The invitation may appear in their Inbox right away.")
        }
        return Text("This guest starts with read-only access. You can suggest a player after adding them.")
    }
}

private struct RecipientEmailField: View {
    @Environment(\.playerContacts) private var contacts
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var requestingPermission = false
    @State private var revision = 0
    @State private var addresses: [ContactEmail] = []
    @Binding var email: String

    private var searching: Bool {
        (requestingPermission || (focused && scenePhase == .active))
            && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        let matches = searching ? ContactEmail.matches(addresses, query: email) : []
        VStack(alignment: .leading, spacing: 0) {
            input
            if !matches.isEmpty {
                Divider().padding(.horizontal, 13)
                Text("From Contacts")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.ink.opacity(0.72))
                    .padding(.horizontal, 14).padding(.top, 9).padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(matches, id: \.email) { match in
                        if match.email != matches.first?.email {
                            Divider().padding(.leading, 57).padding(.trailing, 13)
                        }
                        suggestion(match)
                    }
                }
            }
        }
        .background(.white.opacity(0.68), in: shape)
        .overlay {
            shape.strokeBorder(focused ? Theme.forest : Theme.ink.opacity(0.2), lineWidth: focused ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: .CNContactStoreDidChange).receive(on: RunLoop.main)) { _ in
            if !requestingPermission { revision += 1 }
        }
        // Load once per active search, never on opening the sheet or on each keystroke.
        .task(id: searching ? revision : nil) {
            addresses = []
            guard searching else { return }
            if contacts.needsPermission() {
                requestingPermission = true
                await contacts.requestPermission()
                requestingPermission = false
                guard !Task.isCancelled else { return }
                // The system prompt can temporarily take focus away from the field.
                focused = true
            }
            let loaded = await contacts.loadEmails()
            guard !Task.isCancelled else { return }
            addresses = loaded
        }
    }

    private var input: some View {
        HStack(spacing: 10) {
            Image(systemName: focused ? "magnifyingglass" : "envelope")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.forest)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            TextField("Apple Account email", text: $email, prompt: Text("Name or email"))
                .keyboardType(.emailAddress)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .foregroundStyle(Theme.ink)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { focused = false }
                .accessibilityIdentifier("group-email")
                .frame(minHeight: 50)
            if !email.isEmpty {
                Button {
                    email = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.ink.opacity(0.5))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear recipient email")
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, email.isEmpty ? 13 : 0)
    }

    private func suggestion(_ match: ContactEmail) -> some View {
        let nameLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 7))
        return Button {
            email = match.email
            focused = false
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.rectangle")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Theme.sage, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    nameLayout {
                        Text(match.name ?? String(localized: "Contact"))
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.ink)
                        if let label = match.label, !label.isEmpty {
                            Text(verbatim: label)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Theme.sage.opacity(0.72), in: Capsule())
                        }
                    }
                    Text(verbatim: match.email).foregroundStyle(Theme.ink.opacity(0.84))
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.left").font(.subheadline.bold()).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.forest)
            .font(.subheadline)
            .padding(.horizontal, 13).padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Fills the email field")
        .accessibilityIdentifier("group-email-suggestion")
    }
}

private struct PlayerSuggestionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selection: UUID?
    @State private var correcting = false
    @State private var removing = false
    @State private var failed = false
    let guest: InvitationGroup.Guest
    let group: InvitationGroup
    let session: GameSession
    let recap: SharedSessionRecap
    let ownerID: UUID
    let managing: Bool
    let apply: (InvitationGroup) -> Void

    init(guest: InvitationGroup.Guest, group: InvitationGroup, session: GameSession, recap: SharedSessionRecap,
         ownerID: UUID, managing: Bool, apply: @escaping (InvitationGroup) -> Void) {
        self.guest = guest
        self.group = group
        self.session = session
        self.recap = recap
        self.ownerID = ownerID
        self.managing = managing
        self.apply = apply
        _selection = State(initialValue: guest.suggestion?.entryID)
    }

    private var rows: [Int] { session.entries.indices.filter { session.entries[$0].playerID != ownerID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(correcting ? "Change suggestion?" : "Suggest a player")
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(verbatim: guest.email).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.body.bold())
                            .frame(width: 36, height: 36).background(.white.opacity(0.76), in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                }
                if correcting { confirmation } else { picker }
            }
            .foregroundStyle(Theme.forest)
            .padding(20).padding(.top, 10)
        }
        .background(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize || (!correcting && rows.count > 4)
                             ? [.large] : [.height(correcting ? 465 : 515), .large])
        .alert(managing ? "Remove access?" : "Remove recipient?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { commit(remove: true) }
        } message: {
            if managing {
                Text("This guest will lose access and the play will stop counting in their stats. Other guests keep access.")
            }
        }
        .alert("This invitation changed", isPresented: $failed) {
            Button("OK") { dismiss() }
        } message: { Text("Review the latest recipients and try again.") }
    }

    @ViewBuilder private var picker: some View {
        VStack(spacing: 0) {
            option(row: nil)
            ForEach(rows, id: \.self) { row in
                Divider().padding(.horizontal, 16)
                option(row: row)
            }
        }
        .modifier(InvitationPanel())
        Text("You can suggest each player to one guest.")
            .font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
        Button {
            if selection == guest.suggestion?.entryID { dismiss() }
            else if managing { correcting = true }
            else { commit() }
        } label: { Text("Done").modifier(PrimaryButton()) }
        .buttonStyle(.plain)
        .accessibilityIdentifier("save-player-suggestion")
        Button(role: .destructive) { removing = true } label: {
            Text(managing ? "Remove access" : "Remove recipient").font(.subheadline).foregroundStyle(Theme.rust)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityIdentifier("remove-group-guest")
    }

    private func option(row: Int?) -> some View {
        let entry = row.map { session.entries[$0] }
        let reserved = entry.flatMap { group.reservation(for: $0, except: guest) }
        let selected = selection == entry?.id
        return Button { selection = entry?.id } label: {
            HStack(spacing: 12) {
                Image(systemName: reserved != nil ? "lock.fill" : selected ? "checkmark.circle.fill" : "circle")
                    .font(reserved == nil ? .title3 : .body)
                    .foregroundStyle(selected ? Theme.forest : Theme.ink.opacity(reserved == nil ? 0.4 : 0.72))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.map(recap.playerLabel(at:)) ?? String(localized: "View only"))
                        .font(.headline)
                        .foregroundStyle(reserved != nil ? Theme.ink.opacity(0.72) : selected ? Theme.forest : Theme.ink)
                    if let reserved {
                        Text("Reserved for \(reserved.email)").font(.footnote).foregroundStyle(Theme.ink.opacity(0.72))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if row == nil { Image(systemName: "eye").accessibilityHidden(true) }
            }
            .padding(16)
            .frame(minHeight: 56)
            .background(Theme.sage.opacity(selected ? 0.58 : 0), in: .rect(cornerRadius: 18))
            .contentShape(.rect)
        }
        .buttonStyle(SuggestionOptionStyle())
        .disabled(reserved != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(row.map { "group-player-\($0)" } ?? "group-view-only")
    }

    @ViewBuilder private var confirmation: some View {
        VStack(spacing: 0) {
            comparison("Current", row: guest.row(in: session))
            Divider().padding(.leading, 16)
            comparison("New", row: rows.first { session.entries[$0].id == selection })
        }
        .modifier(InvitationPanel())
        if selection == nil {
            GroupNotice(icon: "eye", title: "This guest will be view only",
                        message: "The play will stop counting in their stats. Everyone keeps read-only access.")
        } else if guest.suggestion == nil {
            GroupNotice(icon: "person.crop.circle", title: "This guest decides whether to count the play",
                        message: "Their stats stay the same until they confirm. Everyone keeps read-only access.")
        } else {
            GroupNotice(icon: "arrow.triangle.2.circlepath", title: "Only this guest needs to confirm again",
                        message: "The play won’t count in their stats until they confirm the new player. Everyone keeps read-only access.")
        }
        Button { commit() } label: { Text("Change suggestion").modifier(PrimaryButton()) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("confirm-player-change")
        Button("Cancel") { dismiss() }.frame(maxWidth: .infinity, minHeight: 44)
    }

    private func comparison(_ label: LocalizedStringKey, row: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                .frame(minWidth: 66, alignment: .leading)
            Text(row.map(recap.playerLabel(at:)) ?? String(localized: "View only"))
                .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
    }

    private func commit(remove: Bool = false) {
        var updated = group
        do {
            if remove {
                try updated.remove(guest)
            } else {
                let entry = session.entries.first { $0.id == selection }
                guard selection == nil || entry != nil else { throw JournalCloudError.conflict }
                try updated.suggest(entry, to: guest, session: session, ownerID: ownerID)
            }
            apply(updated)
        } catch { failed = true }
    }
}

// Preserve the reservation explanation's contrast even when the control is disabled.
private struct SuggestionOptionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}

private enum InvitationLinkAction {
    case shared, copied

    var detail: Text {
        let status = self == .copied ? Text("Link copied") : Text("Link shared")
        return Text("\(status.fontWeight(.semibold).foregroundStyle(Theme.forest))  ·  Share again")
    }
}

private struct InvitationDelivery: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(SessionSharing.self) private var sharing
    @Environment(\.dismiss) private var dismiss
    @State private var loading: UUID?
    @State private var failed = false
    @State private var presenter = SharePresenter()
    let sessionID: UUID
    @Binding var linkActions: [UUID: InvitationLinkAction]

    var body: some View {
        let guests = sharing.owned[sessionID]?.group?.guests ?? []
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Tap a guest to share or copy a private link. Send it if the invitation hasn’t appeared in their Inbox.")
                        .font(.subheadline).foregroundStyle(Theme.ink)
                    ForEach(guests) { guest in
                        Button { send(guest) } label: { card(for: guest) }
                            .buttonStyle(.plain)
                            .overlay { if loading == guest.id { ProgressView() } }
                    }
                    .disabled(loading != nil)
                    if guests.contains(where: { linkActions[$0.id] != nil }) {
                        Label("These labels describe your last action. They don’t confirm delivery or acceptance.",
                              systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(Theme.ink.opacity(0.75))
                            .padding(.horizontal, 4)
                    }
                }
                .padding(20)
            }
            .background(Theme.cream)
            .navigationTitle("Invitations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Invitation unavailable", isPresented: $failed) {
                Button("OK") {}
            } message: { Text("Check your connection and this guest’s access, then try again.") }
            .background(SharePresentationAnchor(presenter: presenter))
        }
    }

    private func card(for guest: InvitationGroup.Guest) -> some View {
        let action = linkActions[guest.id]
        let icon = action == .copied ? "doc.on.doc" : "square.and.arrow.up"
        // Prefer a line break after @ so the domain doesn't look hyphenated.
        let address = Text(verbatim: guest.email.replacingOccurrences(of: "@", with: "@\u{200B}"))
            .accessibilityLabel(Text(verbatim: guest.email))
        let detail = (action?.detail ?? Text("Share invitation")).foregroundStyle(Theme.ink.opacity(0.72))
        return SessionSharingRow(title: address, detail: detail, icon: typeSize.isAccessibilitySize ? nil : icon,
                                 emphasizedIcon: action != nil)
            .multilineTextAlignment(.leading)
    }

    private func send(_ guest: InvitationGroup.Guest) {
        loading = guest.id
        Task {
            defer { loading = nil }
            do {
                let url = try await sharing.invitationURL(for: guest, sessionID: sessionID)
                // Distribute only the already-addressed URL. Registering a new
                // CKShare provider here could authorize another participant.
                let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                controller.completionWithItemsHandler = { [id = guest.id] activity, completed, _, error in
                    guard let activity, completed, error == nil else { return }
                    linkActions[id] = activity == .copyToPasteboard ? .copied : .shared
                }
                #if DEBUG && targetEnvironment(simulator)
                if UITestJournal.completeInvitationActivity(controller) { return }
                #endif
                presenter.present(controller)
            } catch { failed = true }
        }
    }
}
