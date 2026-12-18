#if LEDGER_PREVIEW_FEED || (DEBUG && targetEnvironment(simulator))
import CloudKit
import SwiftUI

/// Both a cold-launch CKShare and Settings open the same isolated panel.
struct PreviewFeedPresentation: ViewModifier {
    func body(content: Content) -> some View {
        if let feeds = PreviewFeeds.current {
            @Bindable var feeds = feeds
            content
                .sheet(isPresented: $feeds.presented, onDismiss: feeds.reset) {
                    PreviewFeedView(feeds: feeds)
                }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                    feeds.reset()
                    feeds.presented = false
                }
        } else {
            content
        }
    }
}

private struct PreviewFeedView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    let feeds: PreviewFeeds
    @State private var hosting = false
    @State private var inviting = false
    @State private var address = ""
    @State private var nonce = UUID()
    @State private var ending: PreviewFeed?

    private var visible: [PreviewFeed] { hosting ? feeds.snapshot.hosting : feeds.snapshot.inbox }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Perspective", selection: $hosting) {
                        Text("Inbox").tag(false)
                        Text("Hosting").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } header: {
                    #if targetEnvironment(simulator)
                    Label("Simulator · Synthetic data", systemImage: "iphone")
                    #else
                    Label("Ledger Preview · Synthetic data", systemImage: "testtube.2")
                    #endif
                } footer: {
                    Text(hosting ? "Choose each recap to share with one guest. Your journal stays private."
                         : "View only. These recaps stay out of your journal and stats.")
                }

                if feeds.rejectedInvitation {
                    Label("This invitation isn’t for a private, view-only Preview feed.", systemImage: "lock.slash")
                }
                if let problem = feeds.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.rust)
                }
                if let invitation = feeds.invitation {
                    let code = invitation.zone.zoneName.dropFirst(PreviewFeed.prefix.count).prefix(8)
                    Section("Private invitation · Feed \(code)") {
                        Text("Accept to view current and future sample recaps from this host. You can leave at any time.")
                        Button("Accept feed") {
                            hosting = false
                            perform(.accept(invitation))
                        }
                        .disabled(feeds.lastCheck == nil)
                        Button("Not now", role: .cancel) { feeds.invitation = nil }
                    }
                }

                ForEach(visible) { feed in
                    feedSection(feed)
                }
                if visible.isEmpty && feeds.invitation == nil && feeds.problem == nil && !feeds.busy {
                    ContentUnavailableView(hosting ? "No hosted feeds" : "Inbox is empty",
                                           systemImage: hosting ? "person.crop.circle.badge.plus" : "tray",
                                           description: Text(emptyHint))
                        .listRowBackground(Color.clear)
                }

                if hosting && (!feeds.isSimulation || visible.isEmpty) {
                    Button {
                        nonce = UUID()
                        inviting = true
                    } label: {
                        Label("New private feed", systemImage: "plus.circle.fill")
                    }
                    .disabled(feeds.lastCheck == nil)
                }
                if let lastCheck = feeds.lastCheck {
                    Text("Last refresh \(lastCheck.formatted(date: .omitted, time: .standard))")
                        .font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
            .disabled(feeds.busy)
            .scrollContentBackground(.hidden)
            .background(Theme.cream)
            .navigationTitle("Recap feeds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if feeds.busy {
                        ProgressView()
                    } else {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await feeds.refresh() } }
                    }
                }
            }
            .alert("New feed \(nonce.uuidString.prefix(8))", isPresented: $inviting) {
                TextField("Apple Account email", text: $address)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Cancel", role: .cancel) { address = "" }
                Button("Authorize guest") {
                    perform(.invite(address: address.trimmingCharacters(in: .whitespacesAndNewlines), nonce: nonce))
                    address = ""
                }
                .disabled(!address.contains("@"))
            } message: {
                #if targetEnvironment(simulator)
                Text("Enter guest@example.invalid to simulate an invitation. Nothing will be sent.")
                #else
                Text("This authorizes one test account to view the sample recaps you add. Send the link separately. Canceling link delivery won’t revoke access.")
                #endif
            }
            .alert(hosting ? "Revoke feed?" : "Leave feed?", isPresented: Binding(
                get: { ending != nil }, set: { if !$0 { ending = nil } }
            ), presenting: ending) { feed in
                Button(hosting ? "Revoke" : "Leave", role: .destructive) {
                    perform(hosting ? .revoke(feed) : .leave(feed))
                }
                Button("Cancel", role: .cancel) {}
            } message: { feed in
                Text(hosting ? "Delete all samples in feed \(feed.code) and end the guest’s access?"
                     : "You’ll lose access to all recaps in feed \(feed.code).")
            }
        }
        .tint(Theme.forest)
        .preferredColorScheme(.light)
        .task(id: phase) {
            guard phase == .active else { return }
            if feeds.isSimulation {
                await feeds.refresh()
                return
            }
            // Preserve a brief loss of access even when the path immediately recovers.
            await feeds.monitorConnectivity(sessionSharingConnectivity(bufferingPolicy: .unbounded))
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { feeds.reset() }
        }
    }

    private var emptyHint: String {
        #if targetEnvironment(simulator)
        hosting ? "Create a sample invitation for one guest." : "Open a sample invitation from Hosting."
        #else
        hosting ? "Create a private feed for one guest." : "Open a Preview feed invitation to get started."
        #endif
    }

    private func feedSection(_ feed: PreviewFeed) -> some View {
        Section {
            if hosting, let link = feed.link, feed.access != .ended {
                ShareLink(item: link) { Label("Send invitation link", systemImage: "square.and.arrow.up") }
            }
            #if DEBUG && targetEnvironment(simulator)
            if hosting && feed.access == .pending {
                Button("Open sample link") {
                    feeds.invitation = .simulated(feed.id)
                    hosting = false
                }
            }
            #endif
            if feed.access == .accepted {
                ForEach(feed.recaps) { recap in
                    recapRow(recap, in: feed)
                }
                if hosting {
                    ForEach(PreviewRecap.Game.allCases, id: \.self) { game in
                        if !feed.recaps.contains(where: { $0.game == game }) {
                            Button { perform(.publish(feed, PreviewRecap(game))) } label: {
                                Label("Share \(game.title)", systemImage: "plus.circle")
                            }
                        }
                    }
                } else if feed.recaps.isEmpty {
                    Text("No recaps shared yet.").foregroundStyle(.secondary)
                } else if !feeds.isSimulation && feed.recaps == [PreviewRecap(.grove)] {
                    Button("Run access check") { Task { await feeds.auditGuestAccess(feed) } }
                    Text("Checks this sample’s fields and tries one score edit as a guest. CloudKit should deny it.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let audit = feeds.guestAudit, audit.zone == feed.id {
                        Text(audit.result.message).font(.footnote)
                    }
                }
            }
            Button(hosting ? "Revoke feed" : "Leave feed", role: .destructive) { ending = feed }
        } header: {
            HStack {
                Text("Feed \(feed.code)")
                Spacer()
                switch feed.access {
                case .pending: Text("Awaiting guest")
                case .accepted: Label(hosting ? "Guest accepted" : "View only", systemImage: "lock.fill")
                case .ended: Text("Access ended")
                }
            }
        }
    }

    private func recapRow(_ recap: PreviewRecap, in feed: PreviewFeed) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: recap.game == .grove ? "tree.fill" : "sailboat.fill")
                    .font(.title2).foregroundStyle(Theme.forest).accessibilityHidden(true)
                    .frame(width: 46, height: 46).background(Theme.sage, in: .circle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(recap.game.title).font(.headline).foregroundStyle(Theme.ink)
                    Text(recap.game.day).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 20) {
                score("Fern", recap.fern, won: recap.fern > recap.game.moss)
                score("Moss", recap.game.moss, won: recap.game.moss > recap.fern)
            }
            DisclosureGroup("Record fields") {
                Text("\(PreviewRecap.recordType) / \(recap.game.rawValue)\ngame = \(recap.game.title)\nday = \(recap.game.day)\nfern = \(recap.fern)\nmoss = \(recap.game.moss)")
                    .font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            if hosting {
                HStack {
                    Button(recap.corrected ? "Undo correction" : "Add 5 to Fern") {
                        var edit = recap
                        edit.corrected.toggle()
                        perform(.publish(feed, edit))
                    }
                    Spacer()
                    Button("Remove", role: .destructive) { perform(.remove(feed, recap)) }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 6)
    }

    private func score(_ name: String, _ points: Int, won: Bool) -> some View {
        HStack(spacing: 6) {
            Text("\(name) \(points)").font(.subheadline.weight(.semibold))
            if won { Image(systemName: "trophy.fill").foregroundStyle(Theme.gold).accessibilityLabel("Winner") }
        }
        .accessibilityElement(children: .combine)
    }

    private func perform(_ action: PreviewFeedAction) {
        Task { await feeds.refresh(after: action) }
    }
}
#endif
