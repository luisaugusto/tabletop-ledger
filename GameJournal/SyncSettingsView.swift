import Foundation
import SwiftUI

private extension JournalSyncStatus {
    @MainActor var title: String {
        title(device: UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")
    }
}

struct SyncSettingsLink: View {
    let sync: JournalSync

    var body: some View {
        NavigationLink {
            SyncSettingsView(sync: sync)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("iCloud Sync")
                Text(sync.status.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("iCloud Sync")
        .accessibilityValue(sync.status.title)
        .accessibilityIdentifier("icloud-sync-link")
    }
}

enum SyncConfirmation {
    case turnOn(account: String?), turnOff

    var title: String {
        switch self {
        case .turnOn: "Turn on iCloud Sync?"
        case .turnOff: "Turn off iCloud Sync?"
        }
    }

    var action: String {
        switch self {
        case .turnOn: "Turn On"
        case .turnOff: "Turn Off"
        }
    }

    var message: String {
        switch self {
        case .turnOn:
            "Your sessions, photos, saved players and player links will sync to private iCloud storage for this Apple Account."
        case .turnOff:
            "Your journal stays on this device. The iCloud copy remains available on your other devices."
        }
    }

    @MainActor
    func apply(to sync: JournalSync) async throws {
        switch self {
        case .turnOn(let account):
            try await sync.turnOn(expectedAccount: account)
            await sync.refresh()
        case .turnOff:
            try sync.turnOff()
        }
    }
}

private extension View {
    func syncConfirmation(_ confirmation: SyncConfirmation?, isPresented: Binding<Bool>, sync: JournalSync,
                          onError: @escaping (Error) -> Void) -> some View {
        alert(confirmation?.title ?? "iCloud Sync", isPresented: isPresented, presenting: confirmation) { choice in
            Button("Cancel", role: .cancel) {}
            Button(choice.action) {
                Task {
                    do { try await choice.apply(to: sync) }
                    catch { onError(error) }
                }
            }
        } message: { choice in
            Text(choice.message)
        }
    }
}

struct SyncSettingsView: View {
    let sync: JournalSync
    @State private var confirmation: SyncConfirmation?
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 23) {
                statusCard
                scope
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                confirmation = sync.showsTurnOff ? .turnOff : .turnOn(account: sync.verifiedAccount)
                confirming = true
            } label: {
                Text(sync.showsTurnOff ? "Turn Off iCloud Sync" : "Turn On iCloud Sync")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .modifier(PrimaryButton())
            }
            .disabled(!sync.canChange)
            .opacity(sync.canChange ? 1 : 0.55)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.cream)
        }
        .background(Theme.cream)
        .navigationTitle("iCloud Sync")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .syncConfirmation(confirmation, isPresented: $confirming, sync: sync) { error = $0.localizedDescription }
        .alert("Couldn’t change iCloud Sync", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var statusCard: some View {
        HStack(alignment: .top, spacing: 12) {
            SyncIcon(symbol: sync.status.icon)
            VStack(alignment: .leading, spacing: 5) {
                Text(sync.status.title).font(.headline).foregroundStyle(Theme.forest)
                Text(sync.status.detail).font(.subheadline).foregroundStyle(Theme.ink)
                if JournalSync.showsPreviewDiagnostics(bundleID: Bundle.main.bundleIdentifier),
                   let diagnostic = sync.previewDiagnostic {
                    Text("Diagnostic code: \(diagnostic.rawValue)")
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("icloud-sync-diagnostic")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(Theme.sage.opacity(0.60), in: .rect(cornerRadius: 20))
    }

    private var scope: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What syncs").font(.title3.bold()).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                scopeRow("Sessions", detail: "Scores, notes, and attached photos.", symbol: "calendar")
                Divider().padding(.leading, 65)
                scopeRow("Saved players", detail: "Players and your private links to shared sessions.", symbol: "person.2")
            }
            .background(.white.opacity(0.58), in: .rect(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.ink.opacity(0.08)))

            Label {
                Text("Sync uses your private iCloud storage. Your address book stays separate.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock").foregroundStyle(Theme.forest).accessibilityHidden(true)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
    }

    private func scopeRow(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            SyncIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Theme.ink)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}

@Observable @MainActor
final class FirstSaveSyncOffer {
    private(set) var sessionID: UUID?
    var showingSheet = false
    var confirmation: SyncConfirmation?
    var problem: JournalSyncStatus?

    var isPresenting: Bool { showingSheet || confirmation != nil }

    func present(for sessionID: UUID) {
        self.sessionID = sessionID
        showingSheet = true
    }

    func showProblem(_ error: Error) {
        switch error as? JournalCloudError {
        case .signedOut: problem = .signedOut
        case .accountChanged: problem = .accountChanged
        case .offline: problem = .offline
        default: problem = .unavailable
        }
    }
}

struct SyncOfferPresentation: ViewModifier {
    @Environment(JournalStore.self) private var store
    @Bindable var offer: FirstSaveSyncOffer
    let sync: JournalSync
    @State private var confirming = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $offer.showingSheet, onDismiss: {
                // Only an explicit request can continue past the sheet's dismissal.
                confirming = offer.confirmation != nil
            }) {
                SyncOfferSheet {
                    await sync.refresh(checkAccount: true)
                    guard !Task.isCancelled, offer.showingSheet else { return }
                    defer { offer.showingSheet = false }
                    guard !store.syncEnabled else { return }
                    switch sync.accountCheck {
                    case .success(let account) where sync.canChange:
                        offer.confirmation = .turnOn(account: account)
                    case .failure(let error):
                        offer.showProblem(error)
                    default:
                        offer.problem = .unavailable
                    }
                }
            }
            .syncConfirmation(offer.confirmation, isPresented: $confirming, sync: sync, onError: offer.showProblem)
            .onChange(of: confirming) { _, visible in
                if !visible { offer.confirmation = nil }
            }
    }
}

private struct SyncOfferSheet: View {
    @Environment(JournalStore.self) private var store
    @State private var reported = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var checking = false
    @State private var height: CGFloat = 440
    let enable: () async -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
                    Label("Saved on this \(device) only", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(Theme.forest)
                    Text("iCloud privately syncs your sessions, photos and saved players across devices signed in to your Apple Account.")
                    Text("You can also turn on sync in Me → Settings.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink.opacity(0.75))
                    Button {
                        store.analytics.capture(.prompt(.sync, .accept))
                        checking = true
                    } label: {
                        if checking {
                            ProgressView("Checking iCloud…")
                                .tint(.white)
                                .modifier(PrimaryButton())
                        } else {
                            Label("Enable iCloud Sync", systemImage: "icloud")
                                .modifier(PrimaryButton())
                        }
                    }
                    .disabled(checking)
                    .padding(.top, 6)
                    Button(role: .cancel) {
                        store.analytics.capture(.prompt(.sync, .skip))
                        checking = false
                        dismiss()
                    } label: {
                        Text("Not now")
                            .font(.headline)
                            .foregroundStyle(Theme.forest)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(.rect)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
            }
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
        }
        .foregroundStyle(Theme.ink)
        .buttonStyle(.plain)
        .scrollBounceBehavior(.basedOnSize)
        .presentationBackground(Theme.cream)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(height), .large])
        .onAppear {
            guard !reported else { return }
            reported = true
            store.analytics.capture(.prompt(.sync, .shown))
        }
        .task(id: checking) {
            if checking { await enable() }
        }
    }

    private var header: some View {
        let title = Text("Sync with iCloud?")
            .font(.title.bold())
            .accessibilityAddTraits(.isHeader)
        return ViewThatFits(in: .horizontal) {
            title
                .fixedSize()
                .padding(.top, 28)
                .padding(.leading, 24)
                .padding(.trailing, 112)
                .frame(maxWidth: .infinity, minHeight: 138, alignment: .topLeading)
                .background(ForestArtwork())
            VStack(alignment: .leading, spacing: 0) {
                title
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(.top, 30)
                ForestArtwork().frame(height: 128)
            }
        }
    }
}

struct SyncOfferProblem: View {
    let status: JournalSyncStatus
    let dismiss: () -> Void

    private var resolution: String {
        switch status {
        case .signedOut: "Sign in to iCloud in the Settings app."
        case .accountChanged: "Check which Apple Account is signed in to iCloud before trying again."
        case .offline: "Reconnect to the internet."
        default: "Check your connection and iCloud settings."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(status.title, systemImage: status.icon)
                .font(.headline)
                .foregroundStyle(Theme.forest)
            Text("Your session is saved on this device. \(resolution) Try again in Me → Settings → iCloud Sync.")
                .font(.subheadline)
                .foregroundStyle(Theme.ink)
            Button(action: dismiss) {
                Text("Done")
                    .font(.headline)
                    .foregroundStyle(Theme.forest)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.7), in: .rect(cornerRadius: 14))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.sage.opacity(0.6), in: .rect(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.forest.opacity(0.1)))
    }
}

private struct SyncIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(Theme.forest)
            .frame(width: 37, height: 37)
            .background(Theme.sage, in: .rect(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}
