#if DEBUG && targetEnvironment(simulator)
import SwiftUI

struct BGDBPrototypeView: View {
    enum Mode {
        case mock
        case live

        init?(arguments: [String]) {
            if arguments.contains("--bgdb-autocomplete-mock") {
                self = .mock
            } else if arguments.contains("--bgdb-autocomplete-live") {
                self = .live
            } else {
                return nil
            }
        }
    }

    private static let comparisonQueries = [
        "Wingspan", "Everdell", "Everdell: Newleaf", "Ticket to Ride: Europe",
        "Vantage", "Mü & More", "everd", "wingspn", "zzqgh125noresult"
    ]

    private let mode: Mode
    @State private var autocomplete: BGDBAutocomplete
    @State private var selectedTitle: String?
    @FocusState private var editingTitle: Bool

    init(mode: Mode) {
        self.mode = mode
        _autocomplete = State(initialValue: BGDBAutocomplete(load: { request in
            switch mode {
            case .mock: return try Self.mockResponse(to: request)
            case .live: return try await Self.liveSession.data(for: request)
            }
        }))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Game name") {
                    TextField("Game name", text: Binding(get: { autocomplete.title }, set: search))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($editingTitle)
                        .onSubmit { useTitle() }
                    Button("Use typed name") { useTitle() }
                        .disabled(autocomplete.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let selectedTitle {
                        LabeledContent("Selected name", value: selectedTitle)
                    }
                }

                if autocomplete.state != .idle {
                    Section("Suggestions") { suggestions }
                }

                Section {
                    Menu("Comparison queries") {
                        ForEach(Self.comparisonQueries, id: \.self) { query in
                            Button(query) {
                                search(query)
                                editingTitle = false
                            }
                        }
                    }
                } footer: {
                    switch mode {
                    case .mock: Text("Offline mock responses.")
                    case .live: Text("Searches of at least 3 characters are sent to The Board Game Database.")
                    }
                }
            }
            .navigationTitle("BGDB prototype")
        }
        .onDisappear { autocomplete.cancel() }
    }

    @ViewBuilder private var suggestions: some View {
        switch autocomplete.state {
        case .idle: EmptyView()
        case .loading: ProgressView("Searching…")
        case let .results(names, elapsed):
            if names.isEmpty { Text("No matches") }
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                Button("\(index + 1). \(name)") { useTitle(name) }
            }
            if let elapsed { timing(elapsed) }
            else { Text("Cached response").font(.footnote).foregroundStyle(.secondary) }
        case let .failed(category, elapsed, retryAt):
            if let retryAt {
                cooldown(until: retryAt)
            } else {
                Text("Search failed (\(category.rawValue)).")
            }
            timing(elapsed)
            Button("Search again") { search(autocomplete.title) }
        case let .coolingDown(until):
            cooldown(until: until)
            Button("Search again") { search(autocomplete.title) }
        }
    }

    private func timing(_ elapsed: Duration) -> some View {
        let parts = elapsed.components
        let milliseconds = Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
        return Text("\(milliseconds.formatted(.number.precision(.fractionLength(1)))) ms")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func cooldown(until date: Date) -> some View {
        Text("Rate limited. Try again after \(date.formatted()).")
    }

    private func search(_ title: String) {
        selectedTitle = nil
        autocomplete.updateTitle(title)
    }

    private func useTitle(_ suggestion: String? = nil) {
        guard !autocomplete.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        selectedTitle = autocomplete.useTitle(suggestion)
        editingTitle = false
    }

    private static let liveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 5
        return URLSession(configuration: config, delegate: RejectHTTPRedirects(), delegateQueue: nil)
    }()

    private static func mockResponse(to request: URLRequest) throws -> (Data, URLResponse) {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ?? ""
        let titles = ["Everdell", "Everdell: Newleaf", "Everdell: Collector’s Edition", "Wingspan", "Wingspan Asia"]
        let data = try JSONEncoder().encode(["suggestions": titles.filter { $0.localizedCaseInsensitiveContains(query) }])
        return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                      headerFields: ["Cache-Control": "max-age=30"])!)
    }
}
#endif
