import SwiftUI

// A Simulator-only scratchpad. No storage, production bundle or network code.
@main struct TableArchiveLab: App {
    var body: some Scene { WindowGroup { GameNameDemo() } }
}

private enum Scenario: String, CaseIterable {
    case matches = "Matches"
    case empty = "Empty"
    case offline = "Offline"
    case limit = "429"

    static let initial = allCases.first { CommandLine.arguments.dropFirst().contains($0.rawValue) } ?? .matches

    @MainActor func makeLookup() -> Autocomplete {
        Autocomplete(report: IsolatedDiagnostics().report) { request in
            var code = 200
            var body = Data("[]".utf8)
            switch self {
            case .matches:
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
                let rows = try Suggestion.decode(Data("""
                    [
                      {"name":"Everdell","type":"boardgame","year":2018},
                      {"name":"Everdell: Newleaf","type":"boardgameexpansion","year":2022},
                      {"name":"Everdell: Pearlbrook","type":"boardgameexpansion","year":2019},
                      {"name":"Wingspan","type":"boardgame","year":2019},
                      {"name":"Ticket to Ride: Europe","year":2005}
                    ]
                    """.utf8))
                body = try JSONEncoder().encode(rows.filter { $0.name.localizedCaseInsensitiveContains(query) })
            case .empty: break
            case .offline: throw URLError(.notConnectedToInternet)
            case .limit: code = 429
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                           headerFields: ["Retry-After": "60"])!
            return Reply(response: response, body: body)
        }
    }
}

private struct GameNameDemo: View {
    @State private var scenario = Scenario.initial
    @State private var lookup = Scenario.initial.makeLookup()
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForestArtwork().frame(height: 144)
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("TableArchive").font(.largeTitle.bold())
                            Text("Tabletop Ledger · Mock data").font(.subheadline)
                        }.padding(.horizontal, 20).padding(.top, 8)
                    }
                VStack(alignment: .leading, spacing: 14) {
                    Text("Game name").font(.title2.bold())
                    HStack {
                        TextField("e.g. Everdell", text: Binding(get: { lookup.text }, set: { lookup.edit($0) }))
                            .accessibilityLabel("Game name").focused($focused)
                            .autocorrectionDisabled().textInputAutocapitalization(.words)
                            .submitLabel(.done).onSubmit { choose(lookup.text) }
                        if !lookup.text.isEmpty {
                            Button { lookup.edit(""); focused = true } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.accessibilityLabel("Clear name")
                        }
                    }
                    .padding(15).background(.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.forest, lineWidth: 1.5) }
                    suggestions
                    Button("Use typed name") { choose(lookup.text) }
                        .modifier(PrimaryButton())
                        .disabled(lookup.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Divider().padding(.vertical, 4)
                    Text("Simulated response").font(.headline)
                    Picker("Simulated response", selection: $scenario) {
                        ForEach(Scenario.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Text("Try a title or change the response. Nothing is sent or saved.")
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.75))
                }.padding(.horizontal, 20)
            }
        }
        .background(Theme.cream.ignoresSafeArea())
        .preferredColorScheme(.light).foregroundStyle(Theme.ink).tint(Theme.forest)
        .task { lookup.edit("Everdell") }
        .onChange(of: scenario) { _, mode in
            let text = lookup.text
            lookup.select(text)
            lookup = mode.makeLookup()
            lookup.edit(text)
        }
    }

    @ViewBuilder private var suggestions: some View {
        switch lookup.state {
        case .matches(let rows) where !rows.isEmpty:
            VStack(spacing: 0) {
                ForEach(rows.prefix(5).indices, id: \.self) { index in
                    let row = rows[index]
                    if index > 0 { Divider() }
                    Button { choose(row.name) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.name).font(.headline)
                                let kind = row.expansion.map { $0 ? "Expansion" : "Base game" } ?? "Type unknown"
                                Text([kind, row.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.75))
                            }
                            Spacer()
                            Image(systemName: "arrow.up.left").foregroundStyle(Theme.forest)
                        }.padding(.vertical, 12).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 16).background(.white.opacity(0.66), in: RoundedRectangle(cornerRadius: 16))
        case .matches: Text("No matches. You can use the name you typed.")
        case .unavailable(.rateLimited), .cooldown: Text("Suggestions paused. You can still use the typed name.")
        case .unavailable: Text("Suggestions unavailable. You can still use the typed name.")
        case .waiting: ProgressView("Looking up names…")
        case .idle:
            if !lookup.text.isEmpty { Label("Name selected", systemImage: "checkmark.circle.fill") }
        }
    }

    private func choose(_ title: String) {
        lookup.select(title)
        focused = false
    }
}
