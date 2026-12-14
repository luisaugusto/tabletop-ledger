import SwiftUI

struct OwnerSessionSharingRow: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    let sessionID: UUID

    var body: some View {
        if sharing?.owned[sessionID] != nil {
            SessionSharingControlsButton(sessionID: sessionID) {
                SessionSharingRow(title: Text("Manage access"), detail: Text("Private, read-only access"), icon: "person.badge.plus")
            }
            .accessibilityIdentifier("manage-session-access")
        } else {
            NavigationLink(value: SessionRoute.inviteToSession(sessionID)) {
                SessionSharingRow(title: Text("Invite to session"), detail: Text("Private, read-only access"), icon: "person.badge.plus")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("invite-to-session")
        }
    }
}

struct InviteToSessionView: View {
    @Environment(JournalStore.self) private var journal
    @Environment(\.dynamicTypeSize) private var typeSize
    let sessionID: UUID

    var body: some View {
        Group {
            if let session = journal.data.sessions.first(where: { $0.id == sessionID }) {
                preview(SessionShareDraft(session: session, journal: journal))
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
            }
        }
        .background(Theme.cream)
        .navigationTitle("Invite to session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(Theme.cream, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }

    private func preview(_ draft: SessionShareDraft) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("What they’ll see")
                        .font(.title2.bold())
                        .foregroundStyle(Theme.forest)
                        .accessibilityAddTraits(.isHeader)
                    SharedRecapCard(recap: draft.recap)
                }
                if typeSize.isAccessibilitySize { accessNotice }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                if !typeSize.isAccessibilitySize { accessNotice }
                SessionSharingControlsButton(sessionID: sessionID, draft: draft) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.plus").accessibilityHidden(true)
                        Text("Choose how to invite")
                    }
                    .modifier(PrimaryButton())
                }
                .accessibilityIdentifier("choose-how-to-invite")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Theme.cream)
            .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
        }
    }

    private var accessNotice: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock")
                .font(.headline)
                .foregroundStyle(Theme.forest)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Private, read-only access").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.forest)
                Text("Only invited people can view this session after accepting. Your notes and photos stay private.")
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
    let sessionID: UUID
    var draft: SessionShareDraft? = nil
    @ViewBuilder let label: () -> Content

    var body: some View {
        Button { opening = true } label: { label() }
            .buttonStyle(.plain)
            .disabled(opening)
            .overlay(alignment: .trailing) {
                if opening { ProgressView().padding(.trailing, 16).accessibilityLabel("Opening iCloud sharing") }
            }
            .background(SharePresentationAnchor(presenter: presenter))
            .task(id: opening) {
                guard opening, let sharing else { return }
                defer { opening = false }
                do {
                    let controller = try await sharing.controls(for: sessionID, draft: draft)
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
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.forest)
                .frame(width: 38, height: 38)
                .background(Theme.sage, in: .rect(cornerRadius: 11))
                .accessibilityHidden(true)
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
            .padding(20)
            .background(Theme.forest)

            VStack(alignment: .leading, spacing: 13) {
                Text("Players & scores").font(.headline).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
                ForEach(recap.players.indices, id: \.self) { index in
                    if index > 0 { Divider().accessibilityHidden(true) }
                    scoreRow(recap.players[index])
                        .accessibilityIdentifier("shared-score-row-\(index)")
                }
                if recap.winnerCount == 0 { Text("No winner recorded").font(.footnote).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(.white.opacity(0.76))
        }
        .clipShape(.rect(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.13))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func scoreRow(_ player: SharedSessionRecap.PlayerScore) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(player.displayName).font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                if player.isWinner {
                    SharingLabel(recap.winnerCount > 1 ? String(localized: "Co-winner") : String(localized: "Winner"), icon: "trophy.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(red: 0.45, green: 0.30, blue: 0.10))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(player.score ?? String(localized: "No score"))
                .font(player.score == nil ? .caption : .title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(player.score == nil ? .secondary : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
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

struct SharedWithMeView: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?

    var body: some View {
        Group {
            if let sessions = sharing?.received, !sessions.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(sessions) { session in
                            NavigationLink(value: SessionRoute.sharedSession(session.id)) {
                                SessionSharingRow(title: Text(session.recap.game), detail: Text(session.recap.dateLabel), icon: "eye")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(20)
                }
            } else {
                ContentUnavailableView("No shared sessions", systemImage: "person.2",
                                       description: Text("Sessions appear here after you accept an invitation."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cream)
        .navigationTitle("Shared with Me")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
    }
}

struct ReceivedSessionView: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @State private var confirmsRemoval = false
    @State private var removalFailed = false
    let id: String

    var body: some View {
        Group {
            if let recap = sharing?.received.first(where: { $0.id == id })?.recap {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        SharingLabel(String(localized: "Read-only session"), icon: "eye")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.forest)
                        SharedRecapCard(recap: recap)
                    }
                    .padding(20)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Shared session actions", systemImage: "ellipsis") {
                            Button("Remove from my view", systemImage: "trash", role: .destructive) { confirmsRemoval = true }
                        }
                        .accessibilityIdentifier("shared-session-actions")
                    }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "eye.slash")
            }
        }
        .background(Theme.cream)
        .navigationTitle("Shared session")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Remove shared session?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) {
                do { try sharing?.removeFromView(id) }
                catch { removalFailed = true }
            }
        } message: {
            Text("This removes the session from your Shared with Me list.")
        }
        .alert("Couldn’t remove shared session", isPresented: $removalFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Try again.")
        }
    }
}

struct SessionInvitationView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accepting = false
    @State private var unavailable = false
    let invitation: SessionInvitation
    let sharing: SessionSharing
    let didAccept: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "lock")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.forest)
                        .padding(14)
                        .background(Theme.sage, in: .rect(cornerRadius: 14))
                        .accessibilityHidden(true)
                    Text("View a shared session")
                        .font(.title2.bold()).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
                    Text("Accept to open the read-only session in Shared with Me.").foregroundStyle(Theme.ink)
                    if unavailable { Text("This invitation is unavailable. Try again later.").foregroundStyle(Theme.ink) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    unavailable = false
                    accepting = true
                } label: {
                    HStack(spacing: 8) {
                        if accepting { ProgressView().tint(.white).accessibilityHidden(true) }
                        Text(accepting ? "Accepting…" : "Accept invitation")
                    }
                    .modifier(PrimaryButton())
                }
                .buttonStyle(.plain)
                .disabled(accepting)
                .accessibilityIdentifier("accept-invitation")
                .padding(20)
                .background(Theme.cream)
            }
            .background(Theme.cream)
            .navigationTitle("Session invitation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not now") { dismiss() }.disabled(accepting)
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(accepting)
        .task(id: accepting) {
            guard accepting else { return }
            defer { accepting = false }
            do {
                try await sharing.accept(invitation)
                didAccept()
                dismiss()
            } catch where !Task.isCancelled {
                unavailable = true
            } catch { }
        }
    }
}
