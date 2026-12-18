import SwiftUI

struct InboxView: View {
    let sharing: SessionSharing
    @State private var review: InboxInvitation?
    @State private var approved: OwnerConnection?
    @State private var detail: String?
    private struct RequestDestination: Hashable {
        let sessionID: UUID
        let requestID: String
    }
    @State private var reviewSession: RequestDestination?
    @State private var checking = false
    @State private var connected: GuestConnection?
    @Environment(\.calendar) private var calendar
    @ScaledMetric private var headerHeight: CGFloat = 147

    private static let sentDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var inbox: SessionInbox { sharing.inbox }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    header
                    VStack(alignment: .leading, spacing: 24) {
                        status
                        connections
                        if !sharing.playerRequests.isEmpty {
                            section("Player requests", items: sharing.playerRequests) { request in
                                Button {
                                    inbox.markRead(request.id)
                                    reviewSession = RequestDestination(sessionID: request.sessionID, requestID: request.id)
                                } label: {
                                    let day = request.date.formatted(.dateTime.month(.abbreviated).day())
                                    InboxRow(title: Text(verbatim: request.game),
                                             subtitle: Text("\(request.guestName) · \(day)"),
                                             unread: inbox.isUnread(request), icon: "person.crop.circle.badge.questionmark")
                                }
                                .accessibilityIdentifier("player-request")
                            }
                        }
                        if !inbox.pending.isEmpty {
                            section("Pending invitations", items: inbox.pending) { item in
                                Button { open(item) } label: {
                                    let unread = inbox.isUnread(item)
                                    InboxRow(title: item.sender.map { Text("From \($0)") } ?? Text("Session invitation"),
                                             subtitle: Text(verbatim: Self.sentDate.string(from: item.date)), unread: unread,
                                             icon: unread ? "envelope.fill" : "envelope.open")
                                }
                                .accessibilityIdentifier("pending-invitation")
                            }
                        }
                        if !sharing.received.isEmpty && inbox.status != .checking {
                            let requests = Dictionary(uniqueKeysWithValues: sharing.guestRequests.map { ($0.id, $0) })
                            section("Accepted recaps", items: sharing.received) { session in
                                Button { reopen(session) } label: {
                                    let date = session.recap.date(in: calendar) ?? session.recap.day
                                    let day = date.formatted(.dateTime.month(.abbreviated).day())
                                    InboxRow(title: Text(verbatim: session.recap.game),
                                             subtitle: Text(verbatim: session.senderName.map { "\(day) · \($0)" } ?? day),
                                             unread: false, icon: "eye")
                                }
                                .accessibilityIdentifier("accepted-recap")
                                if let request = requests[session.id] {
                                    GuestRequestControl(sharing: sharing, request: request)
                                        .padding(.horizontal, 14).padding(.bottom, 14)
                                }
                            }
                        }
                        Label {
                            Text("If you received a link in Messages or Mail, open it there to review your invitation.")
                        } icon: {
                            Image(systemName: "link").foregroundStyle(Theme.forest)
                        }
                        .font(.footnote)
                        .foregroundStyle(Theme.ink.opacity(0.78))
                        .padding(.horizontal, 6)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.cream, in: Theme.sheetShape)
                    .padding(.top, -26)
                }
            }
            .background(Theme.cream)
            .refreshable { await sharing.refresh() }
            .onDisappear { connected = nil }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $detail) { id in ReceivedSessionView(id: id) }
            .navigationDestination(item: $reviewSession) { target in
                SessionDetail(sessionID: target.sessionID, playerRequestID: target.requestID)
                    .toolbar(.hidden, for: .tabBar)
            }
            .sheet(item: $review) { item in
                InboxInvitationReview(item: item, sharing: sharing) { id in
                    review = nil
                    if let id { detail = id }
                }
            }
            .overlay {
                if checking { ProgressView("Checking access…").padding().background(.regularMaterial, in: .rect(cornerRadius: 18)) }
            }
        }
    }

    private var approvalNotice: OwnerConnection? {
        guard let approved, let link = sharing.connectionsByPlayer[approved.playerID],
              link.requestID == approved.requestID, link.recipient == approved.recipient else { return nil }
        return link
    }

    private var header: some View {
        ZStack(alignment: .topLeading) {
            ForestArtwork()
            VStack(alignment: .leading, spacing: 4) {
                Text("Inbox").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                summary.font(.subheadline)
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
        .frame(height: max(147, headerHeight))
    }

    private var isEmpty: Bool {
        inbox.pending.isEmpty && sharing.received.isEmpty && sharing.playerRequests.isEmpty &&
            sharing.requestsToReview.isEmpty && sharing.inboxSuggestions.isEmpty &&
            sharing.sentConnections.isEmpty && approvalNotice == nil
    }

    private var summary: Text {
        let requests = sharing.incomingConnections.count + sharing.requestsToReview.count
        let unread = sharing.unreadCount
        if requests > 0 && unread == 0 {
            return requests == 1 ? Text("1 request to review") : Text("\(requests) requests to review")
        }
        if unread > inbox.unreadCount {
            return requests > 0 ? Text("\(sharing.inboxActionCount) to review") : Text("\(unread) unread")
        }
        if unread > 0 {
            let invites = unread == 1 ? Text("1 unread invite") : Text("\(unread) unread invites")
            guard requests > 0 else { return invites }
            let replies = requests == 1 ? Text("1 request") : Text("\(requests) requests")
            return Text("\(replies) · \(invites)")
        }
        guard inbox.status == .ready else { return Text("Invitations and requests") }
        return isEmpty || !inbox.pending.isEmpty || !sharing.playerRequests.isEmpty ? Text("0 unread") : Text("You’re all caught up")
    }

    @ViewBuilder private var connections: some View {
        if let approvalNotice { OwnerApprovalNotice(link: approvalNotice) }
        if let connected, let current = sharing.guestConnections[connected.id],
           current.accepted, current.offer == connected.offer {
            let owner = current.ownerName.map { Text("Connected with \($0)") } ?? Text("Connected for sharing")
            notice(owner, "Your recaps and stats are unchanged.", "checkmark.circle")
        }
        let requests = sharing.incomingConnections
        let reviews = sharing.requestsToReview
        if !requests.isEmpty || !reviews.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading("Connection requests")
                ForEach(reviews) { request in
                    OwnerRequestCard(sharing: sharing, link: request) { approved = request }
                }
                ForEach(requests) { link in
                    GuestConnectionPrompt(sharing: sharing, link: link, openRecap: {
                        if let recap = sharing.received.first(where: { $0.id == link.id }) { reopen(recap) }
                    }, onConnected: { connected = link })
                }
            }
            .disabled(checking)
        }
        let sent = sharing.sentConnections
        ownerSection(sent.count == 1 ? "Sent request" : "Sent requests", links: sent)
        ownerSection("Suggestions", links: sharing.inboxSuggestions)
    }

    @ViewBuilder private func ownerSection(_ title: LocalizedStringKey, links: [OwnerConnection]) -> some View {
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                heading(title)
                ForEach(links) { link in
                    InboxOwnerConnection(sharing: sharing, link: link)
                }
            }
            .disabled(checking)
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.title2.bold()).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var status: some View {
        if sharing.updatingConnection {
            ProgressView("Updating connection…")
        } else if sharing.offline {
            notice(Text("You’re offline"), "Reconnect to check invitations and open recaps.", "wifi.slash")
        } else {
            switch inbox.status {
            case .checking:
                ProgressView("Checking invitations…")
            case .signedOut:
                notice(Text("Sign in to iCloud"), "Use the Apple Account that received the invitation.", "person.crop.circle")
            case .retry:
                notice(Text("Couldn’t check invitations"), "Check your connection and pull down to try again.", "arrow.clockwise")
            case .withdrawn:
                notice(Text("Invitation unavailable"), "The sender may have removed your access.", "envelope.badge")
            case .ready:
                if isEmpty {
                    notice(Text("No invitations yet"), "You can review invitations addressed to your iCloud account here.", "tray")
                }
            }
        }
    }

    private func notice(_ title: Text, _ subtitle: LocalizedStringKey, _ icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline)
                Text(subtitle).font(.subheadline)
            }
        } icon: {
            Image(systemName: icon)
        }
        .foregroundStyle(Theme.forest)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sage.opacity(0.65), in: .rect(cornerRadius: 16))
    }

    private func section<Item: Identifiable, Content: View>(_ title: LocalizedStringKey, items: [Item],
                                                           @ViewBuilder row: @escaping (Item) -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(title)
            VStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider().padding(.horizontal, 16) }
                    row(item)
                }
            }
            .buttonStyle(.plain)
            .disabled(checking || sharing.offline)
            .background(.white.opacity(0.55), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.ink.opacity(0.08)))
        }
    }

    private func open(_ item: InboxInvitation) {
        checking = true
        Task {
            defer { checking = false }
            do {
                if let id = try await sharing.openInvitation(item, accepting: false) { detail = id }
                else { review = item }
            } catch { review = nil } // The inbox shows the current access or retry status.
        }
    }

    private func reopen(_ session: ReceivedSession) {
        checking = true
        Task {
            defer { checking = false }
            do {
                try await sharing.openRecap(session)
                detail = session.id
            } catch { detail = nil }
        }
    }
}

private struct InboxRow: View {
    let title: Text
    let subtitle: Text
    let unread: Bool
    let icon: String
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 12) {
            if !textSize.isAccessibilitySize {
                Image(systemName: icon).font(.body)
                    .foregroundStyle(unread ? Theme.rust : Theme.forest)
                    .frame(width: 40, height: 40)
                    .background(unread ? Theme.rust.opacity(0.12) : Theme.sage.opacity(0.8), in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                title.font(.headline).foregroundStyle(Theme.forest)
                subtitle.font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72))
                if unread && textSize.isAccessibilitySize { badge }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if unread && !textSize.isAccessibilitySize { badge }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                .foregroundStyle(Theme.forest.opacity(0.72)).accessibilityHidden(true)
        }
        .padding(.horizontal, 15).padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        Text("Unread").font(.caption.weight(.semibold))
            .foregroundStyle(Color(red: 0.59, green: 0.22, blue: 0.09))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Theme.rust.opacity(0.1), in: Capsule())
    }
}

private struct InboxInvitationReview: View {
    let item: InboxInvitation
    let sharing: SessionSharing
    let finish: (String?) -> Void
    @State private var accepting = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "envelope.open.fill").font(.title)
                    .frame(width: 62, height: 62).background(Theme.sage, in: Circle()).accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text("Session invitation").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if let sender = item.sender {
                        Text("From \(sender)").font(.headline).foregroundStyle(Theme.ink)
                    }
                }
                Text("Accept to open the read-only recap. Your stats stay the same unless you confirm you played.")
                    .foregroundStyle(Theme.ink.opacity(0.78))
                Button {
                    accepting = true
                    Task {
                        do { finish(try await sharing.openInvitation(item, accepting: true)) }
                        catch { finish(nil) }
                    }
                } label: {
                    if accepting { ProgressView("Accepting invitation…") }
                    else { Text("Accept invitation").modifier(PrimaryButton(color: Theme.forest)) }
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                Button("Not now") { finish(nil) }.font(.headline).frame(minHeight: 44)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 24).padding(.vertical, 30)
            .disabled(accepting)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationBackground(Theme.cream)
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.height(390), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(accepting)
        .onChange(of: sharing.inbox.pending) { _, pending in
            if !pending.contains(item) && !accepting { finish(nil) }
        }
    }
}
