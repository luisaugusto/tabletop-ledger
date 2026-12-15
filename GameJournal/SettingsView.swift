import PostHog
import SwiftUI

struct SettingsView: View {
    @Environment(JournalStore.self) private var store
    let sync: JournalSync
    @State private var name = ""
    @State private var renaming = false
    @State private var error: String?

    var body: some View {
        List {
            Section("Profile") {
                Button {
                    name = store.me.name
                    renaming = true
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Display name")
                        Text(store.me.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Edit display name")
                .accessibilityValue(store.me.name)
                .accessibilityIdentifier("settings-display-name")
            }

            Section("Sync") {
                SyncSettingsLink(sync: sync)
            }

            if let consent = store.analytics.consent {
                Section {
                    Toggle("Share usage analytics", isOn: Binding(get: { consent.isSharing }, set: consent.setSharing))
                        .accessibilityIdentifier("share-usage-analytics")
                        .accessibilityHint("Shares app usage and diagnostic data with PostHog.")
                } header: {
                    Text("Privacy")
                } footer: {
                    VStack(alignment: .leading, spacing: 12) {
                        AnalyticsDisclosure()
                        Text("Player names, scores, notes, and photos stay in your journal. You can turn sharing off here anytime.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.cream)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .alert("Your name", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save", action: saveName)
        }
        .alert("Couldn’t save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func saveName() {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do {
            try store.renameMe(clean)
            PostHogSDK.shared.capture("profile_name_changed")
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if DEBUG
private final class PreviewAnalyticsSink: AnalyticsSink {
    func capture(_ event: ProductEvent) {}
    func captureWriteFailure(_ operation: JournalWriteOperation) {}
    func captureSyncFailure(_ code: JournalSyncDiagnostic, step: JournalSyncStep) {}
    func captureCatalogFailure(_ failure: CatalogFailure) {}
    func stopAndDiscard() {}
}

#Preview("Settings") {
    let id = "settings-preview-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: id)!
    let consent = AnalyticsConsent(defaults: defaults) { PreviewAnalyticsSink() }
    let store = JournalStore(url: URL.temporaryDirectory.appending(path: "\(id).json"),
                             analytics: ProductAnalytics(consent: consent))
    try? store.renameMe("Casey Fern")
    let sync = JournalSync(store: store, cloud: CloudKitJournal(containerID: nil))

    return NavigationStack {
        SettingsView(sync: sync)
    }
    .environment(store)
    .tint(Theme.forest)
    .preferredColorScheme(.light)
}
#endif
