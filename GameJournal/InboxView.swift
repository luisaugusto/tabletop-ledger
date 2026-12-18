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
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var headerHeight: CGFloat = 147

    private static let sentDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.doesRelativeDateFormatting = true
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private var inbox: SessionInbox { sharing.inbox }

    private enum Anchor { case recaps }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    contents(proxy)
                }
                .background(Theme.cream)
                .refreshable { await sharing.refresh() }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SessionRoute.self) { $0.destination }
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

    private func contents(_ proxy: ScrollViewProxy) -> some View {
        let incoming = sharing.incomingConnections
        let requests = sharing.requestsToReview
        let players = sharing.playerRequests
        let invitations = inbox.invitationsForReview
        let suggestions = sharing.inboxSuggestions
        let guestRequests = sharing.guestRequests
        let sent = guestRequests.filter { $0.state == .pending }
        let pending = !incoming.isEmpty || !requests.isEmpty || !players.isEmpty || !invitations.isEmpty || !sent.isEmpty
        let hasRecaps = !sharing.received.isEmpty && inbox.status != .checking

        return VStack(spacing: 0) {
            header(caughtUp: !pending && hasRecaps && inbox.status == .ready,
                   requestCount: incoming.count + requests.count)
            VStack(alignment: .leading, spacing: 24) {
                status(empty: !pending && suggestions.isEmpty && !hasRecaps && notice == nil)
                if let notice { OwnerApprovalNotice(link: notice) }
                if pending {
                    VStack(alignment: .leading, spacing: 12) {
                        heading("Pending") {
                            if hasRecaps { recapShortcut(proxy) }
                        }
                        ForEach(incoming) { link in
                            GuestConnectionPrompt(sharing: sharing, link: link, placement: .inbox {
                                if let session = sharing.received.first(where: { $0.id == link.id }) {
                                    reopen(session)
                                }
                            })
                            .disabled(checking)
                        }
                        ForEach(requests) { request in
                            OwnerRequestCard(sharing: sharing, link: request) { approved = request }
                        }
                        if !players.isEmpty { playerRequests(players) }
                        if !invitations.isEmpty { invitationList(invitations) }
                        ForEach(sent) { request in
                            GuestRequestControl(sharing: sharing, request: request)
                        }
                    }
                }
                ForEach(suggestions) { link in
                    InboxSuggestion(sharing: sharing, link: link)
                }
                if hasRecaps {
                    recentRecaps(guestRequests)
                        .id(Anchor.recaps)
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
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cream, in: Theme.sheetShape)
            .padding(.top, -26)
        }
    }

    private func recapShortcut(_ proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .default) {
                proxy.scrollTo(Anchor.recaps, anchor: .top)
            }
        } label: {
            HStack(spacing: 4) {
                Text("Recent recaps")
                Image(systemName: "arrow.down").font(.footnote.weight(.semibold)).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.forest)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.vertical, -6)
        .accessibilityIdentifier("jump-to-recaps")
    }

    private func playerRequests(_ requests: [PlayerRequest]) -> some View {
        card {
            ForEach(requests) { request in
                if request.id != requests.first?.id { divider }
                Button {
                    inbox.markRead(request.id)
                    reviewSession = RequestDestination(sessionID: request.sessionID, requestID: request.id)
                } label: {
                    InboxRow(title: Text("Player request"), subtitle: Text("\(request.guestName) · \(request.game)"),
                             unread: inbox.isUnread(request), icon: "person.crop.circle.badge.questionmark")
                }
                .accessibilityIdentifier("player-request")
            }
        }
    }

    private func invitationList(_ items: [InboxInvitation]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Session invitations", font: .headline) { Text("\(items.count) pending") }
                .padding(.top, 6)
            card {
                ForEach(items) { item in
                    if item.id != items.first?.id { divider }
                    Button { open(item) } label: {
                        let unread = inbox.isUnread(item)
                        InboxRow(title: item.sender.map { Text("From \($0)") } ?? Text("Session invitation"),
                                 subtitle: Text(verbatim: Self.sentDate.string(from: item.date)), unread: unread,
                                 icon: unread ? "envelope.fill" : "envelope.open")
                    }
                    .accessibilityIdentifier("pending-invitation")
                }
            }
        }
    }

    private func recentRecaps(_ requests: [GuestRequest]) -> some View {
        // Received sessions already use play-date order. Limit only this view.
        let recent = sharing.received.prefix(3)
        let hasMore = sharing.received.count > recent.count
        return VStack(alignment: .leading, spacing: 10) {
            heading("Recent recaps") {
                if hasMore { Text("\(recent.count) of \(sharing.received.count)") }
            }
            card {
                ForEach(recent) { session in
                    if session.id != recent.first?.id { divider }
                    Button { reopen(session) } label: {
                        let date = session.recap.date(in: calendar) ?? session.recap.day
                        let day = date.formatted(.dateTime.month(.abbreviated).day())
                        InboxRow(title: Text(verbatim: session.recap.game),
                                 subtitle: Text(verbatim: session.senderName.map { "\(day) · \($0)" } ?? day),
                                 unread: false, icon: "eye")
                    }
                    .accessibilityIdentifier("accepted-recap")
                    if let request = requests.first(where: { $0.id == session.id && $0.state != .pending }) {
                        GuestRequestControl(sharing: sharing, request: request)
                            .padding(.horizontal, 14).padding(.bottom, 14)
                    }
                }
                if hasMore {
                    divider
                    NavigationLink(value: SessionRoute.allSharedSessions) {
                        HStack {
                            Text("See all shared sessions").font(.subheadline.weight(.semibold))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
                        }
                        .foregroundStyle(Theme.forest)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 50)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
    }

    private var notice: OwnerConnection? {
        guard let approved, let link = sharing.connectionsByPlayer[approved.playerID],
              link.requestID == approved.requestID, link.recipient == approved.recipient else { return nil }
        return link
    }

    private func header(caughtUp: Bool, requestCount: Int) -> some View {
        ZStack(alignment: .topLeading) {
            ForestArtwork()
            VStack(alignment: .leading, spacing: 4) {
                Text("Inbox").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Group {
                    if caughtUp { Text("You’re all caught up") }
                    else if requestCount == 0 { Text("\(sharing.unreadCount) unread") }
                    else if sharing.unreadCount > 0 { Text("\(sharing.inboxBadge) to review") }
                    else if requestCount == 1 { Text("1 request to review") }
                    else { Text("\(requestCount) requests to review") }
                }.font(.subheadline)
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
        .frame(height: max(147, headerHeight))
    }

    @ViewBuilder private func status(empty: Bool) -> some View {
        if sharing.offline {
            notice("You’re offline", "Reconnect to check invitations and open recaps.", "wifi.slash")
        } else {
            switch inbox.status {
            case .checking:
                ProgressView("Checking invitations…")
            case .signedOut:
                notice("Sign in to iCloud", "Use the Apple Account that received the invitation.", "person.crop.circle")
            case .retry:
                notice("Couldn’t check invitations", "Check your connection and pull down to try again.", "arrow.clockwise")
            case .withdrawn:
                notice("Invitation unavailable", "The sender may have removed your access.", "envelope.badge")
            case .ready:
                if empty {
                    notice("No invitations yet", "You can review invitations addressed to your iCloud account here.", "tray")
                }
            }
        }
    }

    private func notice(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, _ icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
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

    private func heading<Accessory: View>(_ title: LocalizedStringKey, font: Font = .title2.bold(),
                                           @ViewBuilder accessory: () -> Accessory) -> some View {
        let label = Text(title).font(font).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
        let trailing = accessory().font(.subheadline).foregroundStyle(connectionSecondary)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                label
                Spacer(minLength: 10)
                trailing
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                trailing
            }
        }
    }

    private var divider: some View { Divider().padding(.horizontal, 16) }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .buttonStyle(.plain)
            .disabled(checking || sharing.offline)
            .background(.white.opacity(0.55), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.ink.opacity(0.08)))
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

private struct InboxSuggestion: View {
    @Environment(JournalStore.self) private var journal
    @Environment(\.dynamicTypeSize) private var typeSize
    let sharing: SessionSharing
    let link: OwnerConnection

    var body: some View {
        if let context = link.context {
            VStack(alignment: .leading, spacing: 8) {
                Label("Suggestion", systemImage: "person.badge.plus")
                    .font(.footnote.weight(.semibold)).foregroundStyle(connectionSecondary)
                Text("Remember \(journal.playerLabel(link.playerID)) for future invites?")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text("\(context.game) · \(context.day, format: guestDate) · \(connectionScoreLabel(context.player.score))")
                    .foregroundStyle(connectionSecondary)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Button {
                        Task {
                            do { try await sharing.askFromInbox(link) }
                            catch { sharing.reportOwnerError(error) }
                        }
                    } label: {
                        Text("Ask to connect")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Theme.sage.opacity(0.8), in: .rect(cornerRadius: 14))
                    }
                    Button { sharing.dismissSuggestion(link) } label: {
                        Text("Dismiss").padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
                .padding(.top, 4)
                .fontWeight(.semibold)
            }
            .font(.subheadline)
            .connectionPanel()
            .disabled(sharing.updatingConnection)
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
