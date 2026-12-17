import SwiftUI

struct PlayerRequestHeader: View {
    let session: ReceivedSession
    let sharing: SessionSharing
    @State private var choosing = false

    var body: some View {
        let status = Label("View only", systemImage: "eye")
        let action = Button {
            choosing = true
        } label: {
            HStack(spacing: 8) {
                Text("I played in this session")
                Image(systemName: "chevron.right").font(.caption)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.sage.opacity(0.8), in: Capsule())
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("request-player")
        .disabled(sharing.offline || sharing.updatingRequest)
        Group {
            if session.canRequest {
                ViewThatFits(in: .horizontal) {
                    HStack { status.fixedSize(); Spacer(); action.fixedSize() }
                    VStack(alignment: .leading, spacing: 8) { status; action }
                }
            } else if session.pendingRequest != nil || session.requestDeclined {
                status
            } else {
                Label("Read-only session", systemImage: "eye")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Theme.forest)
        .sheet(isPresented: $choosing) {
            PlayerRequestSheet(session: session, sharing: sharing)
        }
        .onChange(of: session) { _, _ in choosing = false }
    }
}

private struct PlayerRequestSheet: View {
    let session: ReceivedSession
    let sharing: SessionSharing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var offer: UUID?
    @State private var failed = false

    var body: some View {
        let recap = session.recap
        let rows = recap.requestRows
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Which player were you?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        let day = (recap.date(in: calendar) ?? recap.day).formatted(date: .abbreviated, time: .omitted)
                        Text("\(recap.game) · \(day)").font(.subheadline).foregroundStyle(Theme.ink.opacity(0.74))
                    }
                    Spacer(minLength: 0)
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.headline)
                            .frame(width: 40, height: 40).background(.white.opacity(0.7), in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Cancel")
                }
                VStack(spacing: 10) {
                    ForEach(recap.players.indices, id: \.self) { row in
                        if let token = rows[row] {
                            let selected = token == offer
                            Button { offer = token } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .font(.title2)
                                        .foregroundStyle(Theme.forest.opacity(selected ? 1 : 0.6))
                                        .accessibilityHidden(true)
                                    RequestedPlayerRow(player: recap.players[row], row: row, winners: recap.winnerCount)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 11)
                                .frame(minHeight: 64)
                                .background(selected ? Theme.sage.opacity(0.76) : .white.opacity(0.76), in: .rect(cornerRadius: 16))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 16)
                                        .strokeBorder(Theme.forest.opacity(selected ? 1 : 0.12), lineWidth: selected ? 2 : 1)
                                }
                                .contentShape(.rect)
                            }
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("request-row-\(row)")
                        }
                    }
                }
                VStack(spacing: 14) {
                    Label {
                        Text("Ask the host to match you for this session only. Your stats won’t change.")
                            .foregroundStyle(Theme.ink.opacity(0.8))
                    } icon: { Image(systemName: "lock") }
                    .font(.subheadline)
                    Button {
                        guard let offer else { return }
                        Task {
                            do {
                                try await sharing.changeRequest(in: session, offer: offer)
                                dismiss()
                            } catch { failed = true }
                        }
                    } label: {
                        Text(sharing.updatingRequest ? "Sending…" : "Send request").modifier(PrimaryButton())
                    }
                    .disabled(offer == nil || sharing.offline)
                    .opacity(offer == nil || sharing.offline ? 0.5 : 1)
                    .accessibilityIdentifier("send-player-request")
                }
            }
            .foregroundStyle(Theme.forest)
            .buttonStyle(.plain)
            .disabled(sharing.updatingRequest)
            .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationBackground(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize > .large || rows.count > 3 ? [.large] : [.height(450), .large])
        .interactiveDismissDisabled(sharing.updatingRequest)
        .requestError($failed)
    }
}

private struct RequestedPlayerRow: View {
    let player: SharedSessionRecap.PlayerScore
    let row: Int
    let winners: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let compact = !typeSize.isAccessibilitySize
        let layout = compact ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.displayName).font(.headline)
                let position = Text("Player \(row + 1)").foregroundStyle(Theme.ink.opacity(0.72))
                if player.isWinner {
                    let result = winners > 1 ? Text("Co-winner") : Text("Winner")
                    Text("\(position) · \(Image(systemName: "trophy.fill")) \(result)")
                        .font(.subheadline).foregroundStyle(Color(red: 0.45, green: 0.30, blue: 0.10))
                } else {
                    position.font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let score = player.score {
                Text("\(Text(score).font(.title3.weight(.semibold))) \(Text("pts").font(.subheadline).foregroundStyle(Theme.ink.opacity(0.72)))")
                    .monospacedDigit()
            } else {
                Text("No score").font(.subheadline)
            }
        }
        .foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct GuestRequestStatus: View {
    let session: ReceivedSession
    let sharing: SessionSharing
    @State private var failed = false

    var body: some View {
        if let intent = session.pendingRequest, let route = session.matchRoute,
           let row = session.recap.pendingRow(intent, route: route) {
            let player = session.recap.players[row]
            VStack(alignment: .leading, spacing: 10) {
                Label("Request pending", systemImage: "clock").font(.headline)
                let score = player.score.map { String(localized: "\($0) points") } ?? String(localized: "No score")
                Text("\(player.displayName) · Player \(row + 1) · \(score)").font(.subheadline.weight(.semibold))
                Text("If the host approves, you decide whether to count this play in your stats.")
                    .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.86))
                Button {
                    Task {
                        do { try await sharing.changeRequest(in: session, offer: nil) }
                        catch { failed = true }
                    }
                } label: {
                    Text(sharing.updatingRequest ? "Withdrawing…" : "Withdraw request")
                        .modifier(RequestOutline())
                }
                .buttonStyle(.plain)
                .disabled(sharing.updatingRequest || sharing.offline)
                .accessibilityIdentifier("withdraw-player-request")
            }
            .padding(16).foregroundStyle(Theme.forest)
            .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
            .requestError($failed)
        } else if session.requestDeclined {
            Label("The host declined your previous request. You can still view this session.", systemImage: "eye")
                .font(.subheadline).foregroundStyle(Theme.forest)
        }
    }
}

struct HostPlayerRequests: View {
    @Environment(SessionSharing.self) private var sharing: SessionSharing?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var failed = false
    let sessionID: UUID
    let requestID: String?

    var body: some View {
        if let sharing {
            let requests = sharing.playerRequests.filter {
                $0.sessionID == sessionID && (requestID == nil || $0.id == requestID)
            }
            ForEach(requests) { request in
                VStack(alignment: .leading, spacing: 14) {
                    Label("Player request", systemImage: "person.crop.circle.badge.questionmark")
                        .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("\(Text(request.guestName).bold()) says they played as")
                        .foregroundStyle(Theme.ink)
                    RequestedPlayerRow(player: request.player, row: request.row, winners: request.winnerCount)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .background(.white.opacity(0.72), in: .rect(cornerRadius: 14))
                    Text("Access stays read-only either way. If you approve, the guest can choose to count this session in their stats.")
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.86))
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Button { answer(request, approve: false, sharing: sharing) } label: {
                            Text("Decline").modifier(RequestOutline())
                        }
                        .accessibilityIdentifier("decline-player-request")
                        Button { answer(request, approve: true, sharing: sharing) } label: {
                            Text("Approve").modifier(PrimaryButton())
                        }
                        .accessibilityIdentifier("approve-player-request")
                    }
                    .buttonStyle(.plain).disabled(sharing.updatingRequest)
                }
                .foregroundStyle(Theme.forest)
                .padding(18)
                .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 20))
                .onAppear { sharing.inbox.markRead(request.id) }
            }
            .requestError($failed)
        }
    }

    private func answer(_ request: PlayerRequest, approve: Bool, sharing: SessionSharing) {
        Task {
            do { try await sharing.answerRequest(request, approve: approve) }
            catch { failed = true }
        }
    }
}

private struct RequestOutline: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(.white.opacity(0.3), in: .rect(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.forest.opacity(0.8), lineWidth: 1.5) }
    }
}

private extension View {
    func requestError(_ failed: Binding<Bool>) -> some View {
        alert("Couldn’t update player request", isPresented: failed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check your connection and the latest shared session, then try again.")
        }
    }
}
