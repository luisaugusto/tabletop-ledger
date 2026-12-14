import Foundation
import SwiftUI

struct SyncSettingsLink: View {
    let sync: JournalSync

    var body: some View {
        NavigationLink {
            SyncSettingsView(sync: sync)
        } label: {
            HStack(spacing: 12) {
                SyncIcon(symbol: "icloud")
                VStack(alignment: .leading, spacing: 3) {
                    Text("iCloud Sync").font(.headline).foregroundStyle(Theme.ink)
                    Text(sync.status.title).font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .background(.white.opacity(0.58), in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("icloud-sync-link")
    }
}

struct SyncSettingsView: View {
    private enum Confirmation {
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
                "Your existing sessions, attached photos, and saved players will sync to the private iCloud storage for this Apple Account."
            case .turnOff:
                "Your journal stays on this iPhone. The iCloud copy remains available on your other devices."
            }
        }
    }

    let sync: JournalSync
    @State private var confirmation: Confirmation?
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
        .alert(confirmation?.title ?? "iCloud Sync", isPresented: $confirming, presenting: confirmation) { choice in
            Button("Cancel", role: .cancel) {}
            Button(choice.action) { Task { await apply(choice) } }
        } message: { choice in
            Text(choice.message)
        }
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
                scopeRow("Saved players", detail: "Player records in Tabletop Ledger.", symbol: "person.2")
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

    private func apply(_ choice: Confirmation) async {
        do {
            switch choice {
            case .turnOn(let account):
                try await sync.turnOn(expectedAccount: account)
                await sync.refresh()
            case .turnOff:
                try sync.turnOff()
            }
        } catch {
            self.error = error.localizedDescription
        }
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
