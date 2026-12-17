import SwiftUI

extension JournalStore {
    func playerLabel(_ id: UUID) -> String {
        guard let player = data.players.first(where: { $0.id == id }) else { return name(id) }
        return PlayerSearch.label(for: player, in: data.players)
    }
}

struct OwnerConnectionPrompt: View {
    @Environment(JournalStore.self) private var journal
    @State private var dismissed: UUID?
    let sharing: SessionSharing
    let session: GameSession

    var body: some View {
        if let link = sharing.candidate(for: session), dismissed != link.nomination.id,
           let row = session.entries.firstIndex(where: { $0.id == link.nomination.entryID }) {
            let entry = session.entries[row]
            let name = journal.name(link.playerID)
            ConnectionCard(
                title: Text("Remember \(journal.playerLabel(link.playerID))?"),
                summary: rowSummary(index: row, score: session.finalScore(for: entry), winner: entry.isWinner),
                explanation: Text("Ask this guest to confirm they’re \(name). If they agree, you can select this connection in future invitations."),
                secondary: "Not now", primary: "Ask to connect",
                cancel: { dismissed = link.nomination.id },
                confirm: {
                    Task {
                        do { try await sharing.updateConnection(link) }
                        catch { sharing.reportOwnerError(error) }
                    }
                }
            )
        } else if sharing.ownerConnections.contains(where: { $0.id == session.id && $0.guestID == nil && $0.state == .pending }) {
            Label("Connection requested", systemImage: "clock")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.forest)
        }
    }
}

struct GuestConnectionPrompt: View {
    let sharing: SessionSharing
    let link: GuestConnection

    var body: some View {
        let name = link.player.displayName
        let row = rowSummary(index: link.proposal.row, score: link.player.score, winner: link.player.isWinner)
        ConnectionCard(
            title: Text("Connect for sharing?"),
            summary: Text("\(name) · \(row)"),
            explanation: Text("The owner wants to remember you as \(name) for future invites. Connecting won’t change your stats or share other sessions."),
            secondary: "Decline", primary: "Connect",
            cancel: { answer(false) }, confirm: { answer(true) }
        )
        .disabled(sharing.updatingConnection)
    }

    private func answer(_ connect: Bool) {
        Task {
            do { try await sharing.answerConnection(link, connect: connect) }
            catch { sharing.reportOwnerError(error) }
        }
    }
}

private func rowSummary(index: Int, score: String?, winner: Bool) -> Text {
    let value = score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
    let row = index + 1
    return winner ? Text("Player \(row) · \(value) · Winner") : Text("Player \(row) · \(value)")
}

private struct ConnectionCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: Text
    let summary: Text
    let explanation: Text
    let secondary: LocalizedStringKey
    let primary: LocalizedStringKey
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "link").accessibilityHidden(true)
                title.accessibilityAddTraits(.isHeader)
            }
            .font(.title3.bold())
            summary.font(.subheadline.weight(.semibold))
            explanation.font(.subheadline).foregroundStyle(Theme.ink)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button(action: cancel) {
                    Text(secondary).font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 46)
                }
                Button(action: confirm) {
                    Text(primary).font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Theme.forest, in: .rect(cornerRadius: 14))
                }
            }
            .buttonStyle(.plain)
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Theme.forest)
        .padding(16)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
    }
}

struct SharingConnectionsView: View {
    @Environment(JournalStore.self) private var journal
    @Environment(SessionSharing.self) private var sharing: SessionSharing?

    var body: some View {
        List {
            Section {
                Label("Each invitation is your choice. Either person can disconnect at any time.", systemImage: "link")
                    .font(.subheadline)
                    .padding(.vertical, 6)
            }
            .listRowBackground(Theme.sage.opacity(0.76))
            if let sharing, !sharing.offline {
                let owners = sharing.ownerConnections.filter { $0.state != .available }
                let guests = sharing.guestConnections.values.filter(\.accepted).sorted { $0.day > $1.day }
                if sharing.updatingConnection {
                    ProgressView("Updating connection…")
                } else if owners.isEmpty && guests.isEmpty {
                    Text(sharing.checkedOwned ? "No sharing connections yet." : "Sharing connections are unavailable. Check iCloud and try again.")
                        .foregroundStyle(.secondary)
                }
                ownerSection(owners.filter { $0.state == .connected }, pending: false, sharing: sharing)
                ownerSection(owners.filter { $0.state == .pending }, pending: true, sharing: sharing)
                if !guests.isEmpty {
                    Section("People who invite you") {
                        ForEach(guests) { link in
                            connectionRow(title: Text("Owner of \(link.game)"),
                                          subtitle: Text("You connected as \(link.player.displayName) · \(link.day, format: guestDate)"),
                                          pending: false, sharing: sharing) {
                                try await sharing.answerConnection(link, connect: false)
                            }
                        }
                    }
                }
            } else {
                Text("Connect to iCloud to manage sharing connections.").foregroundStyle(.secondary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.cream)
        .navigationTitle("Sharing connections")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await sharing?.refresh() }
        .task { await sharing?.refresh() }
    }

    private var guestDate: Date.FormatStyle {
        var style = Date.FormatStyle.dateTime.month().day().year()
        style.timeZone = .gmt
        return style
    }

    @ViewBuilder private func ownerSection(_ links: [OwnerConnection], pending: Bool, sharing: SessionSharing) -> some View {
        if !links.isEmpty {
            Section {
                ForEach(links, id: \.requestID) { link in
                    if let session = journal.data.sessions.first(where: { $0.id == link.id }) {
                        connectionRow(title: Text(journal.playerLabel(link.playerID)),
                                      subtitle: Text("\(session.game) · \(session.date, format: .dateTime.month().day().year())"),
                                      pending: pending, sharing: sharing) {
                            try await sharing.updateConnection(link)
                        }
                    }
                }
            } header: {
                Text(pending ? "Pending requests" : "Players you invite")
            } footer: {
                if !pending {
                    Text("To change who can see a session you’ve shared, open Invite to session.")
                }
            }
        }
    }

    @ViewBuilder private func connectionRow(title: Text, subtitle: Text, pending: Bool,
                                            sharing: SessionSharing, action: @escaping () async throws -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            title.font(.headline)
            subtitle.font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        Button(role: .destructive) {
            Task {
                do { try await action() }
                catch { sharing.reportOwnerError(error) }
            }
        } label: {
            Text(pending ? "Cancel request" : "Disconnect")
        }
        .accessibilityLabel(pending ? Text("Cancel request for \(title)") : Text("Disconnect from \(title)"))
    }
}
