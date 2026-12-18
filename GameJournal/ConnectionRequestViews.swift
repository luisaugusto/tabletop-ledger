import SwiftUI

private struct RequestContext: View {
    let context: ConnectionContext

    private var result: Text {
        let player = context.player
        let score = player.score.map { String(localized: "Score \($0)") } ?? String(localized: "No score")
        let outcome: LocalizedStringKey
        if player.isWinner { outcome = context.winnerCount > 1 ? "Shared win" : "Winner" }
        else { outcome = context.winnerCount == 0 ? "No winner recorded" : "Loss" }
        return Text("Player \(context.row + 1) · \(score) · \(Text(outcome))")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ConnectionHeading(title: Text(context.game)) {
                Text(context.day, format: guestDate).font(.subheadline)
            }
            result.font(.subheadline).foregroundStyle(connectionSecondary)
        }
        .multilineTextAlignment(.leading)
        .padding(14)
        .background(.white.opacity(0.8), in: .rect(cornerRadius: 14))
    }
}

private struct ConsentNote: View {
    var body: some View {
        Text("Nothing is shared automatically. Your stats stay the same.")
            .font(.subheadline).foregroundStyle(connectionSecondary)
    }
}

/// Keep navigation to the recap and review of the request separate. The
/// snapshot presented in the sheet is the one checked again on submission.
struct GuestRequestControl: View {
    var surface: UsageSurface = .recap
    let sharing: SessionSharing
    let request: GuestRequest
    @State private var review: GuestRequest?

    private var owner: Text {
        request.ownerName.map { Text($0).bold() } ?? Text("the session owner").bold()
    }

    private var player: Text { Text(request.context.player.displayName).bold() }

    var body: some View {
        Group {
            switch request.state {
            case .available:
                Button { review = request } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            playerLabel
                            Spacer(minLength: 8)
                            askLabel
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            playerLabel
                            askLabel
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(minHeight: 48)
                    .background(Theme.sage.opacity(0.66), in: .rect(cornerRadius: 13))
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Review the player and session before sending a request.")
                .accessibilityIdentifier("review-guest-request")
            case .pending:
                VStack(alignment: .leading, spacing: 10) {
                    Label("Request pending", systemImage: "clock").font(.headline)
                        .foregroundStyle(Color(red: 0.44, green: 0.27, blue: 0.07))
                    Text("You asked \(owner) to remember you as \(player) for future invites.")
                        .foregroundStyle(Theme.ink)
                    Divider()
                    Button(role: .destructive) { change(request) } label: {
                        Text("Withdraw request").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(red: 0.64, green: 0.23, blue: 0.12))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .padding(.vertical, -6)
                }
                .padding(14)
                .background(Theme.gold.opacity(0.10), in: .rect(cornerRadius: 14))
            case .connected:
                Label("Connected for sharing as \(player)", systemImage: "link")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Theme.sage.opacity(0.66), in: .rect(cornerRadius: 14))
            }
        }
        .foregroundStyle(Theme.forest)
        .multilineTextAlignment(.leading)
        .buttonStyle(.plain)
        .disabled(sharing.updatingConnection)
        .sheet(item: $review) { snapshot in
            GuestRequestReview(request: snapshot, owner: owner, player: player) { send in
                review = nil
                if send { change(snapshot) }
            }
        }
        .onChange(of: request) { _, _ in review = nil }
    }

    private var playerLabel: some View {
        Text("\(request.context.player.displayName) (you)").foregroundStyle(Theme.ink)
    }

    private var askLabel: some View {
        Label("Ask to connect…", systemImage: "link").fontWeight(.semibold)
    }

    private func change(_ snapshot: GuestRequest) {
        Task {
            do { try await sharing.changeGuestRequest(snapshot, surface: surface) }
            catch { sharing.reportOwnerError(error) }
        }
    }
}

private struct GuestRequestReview: View {
    let request: GuestRequest
    let owner: Text
    let player: Text
    let finish: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: "link").font(.title)
                    .frame(width: 60, height: 60).background(Theme.sage, in: Circle()).accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text("Connect for sharing?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("Ask \(owner) to remember you as \(player) for future invites.").foregroundStyle(Theme.ink)
                }
                RequestContext(context: request.context)
                ConsentNote()
                Button { finish(true) } label: {
                    Text("Ask to connect").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Theme.forest, in: .rect(cornerRadius: 14))
                }
                .accessibilityIdentifier("send-guest-request")
                Button("Not now") { finish(false) }.font(.headline).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 24).padding(.vertical, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationBackground(Theme.cream)
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.height(470), .large])
        .presentationDragIndicator(.visible)
    }
}

struct OwnerRequestCard: View {
    var surface: UsageSurface = .recap
    let sharing: SessionSharing
    let link: OwnerConnection
    var onApproval: (() -> Void)?

    var body: some View {
        if let context = link.context {
            VStack(alignment: .leading, spacing: 12) {
                Label {
                    if let guest = link.guestName { Text("From \(guest)") }
                    else { Text("From your guest") }
                } icon: { Image(systemName: "link") }
                .font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("Remember this guest as \(Text(context.player.displayName).bold()) for future invites?")
                    .foregroundStyle(Theme.ink)
                RequestContext(context: context)
                ConsentNote()
                ConnectionActions(secondary: "Decline", primary: "Approve",
                                  cancel: { answer(false) }, confirm: { answer(true) })
            }
            .connectionPanel(highlighted: true)
            .disabled(sharing.updatingConnection)
        }
    }

    private func answer(_ approve: Bool) {
        Task {
            do {
                try await sharing.updateConnection(link, approve: approve, surface: surface)
                if approve { onApproval?() }
            } catch { sharing.reportOwnerError(error) }
        }
    }
}

struct OwnerApprovalNotice: View {
    let link: OwnerConnection

    var body: some View {
        if let context = link.context {
            let guest = link.guestName.map { Text($0).bold() } ?? Text("this guest").bold()
            let name = context.player.displayName
            let period = name.hasSuffix(".") ? "" : "."
            VStack(alignment: .leading, spacing: 8) {
                Label("Connected for sharing", systemImage: "link").font(.headline)
                Text("You can now invite \(guest) as \(Text(name).bold())\(period) You still choose each invite.")
                    .foregroundStyle(Theme.ink)
                Text("Either of you can disconnect in Me → Settings → Sharing connections.")
                    .font(.subheadline).foregroundStyle(connectionSecondary)
            }
            .connectionPanel(highlighted: true)
        }
    }
}
