import SwiftUI

struct CatalogAttribution: View {
    var body: some View {
        Link(destination: URL(string: "https://theboardgamedb.com/")!) {
            Label("Data from theboardgamedb.com", systemImage: "arrow.up.right.square")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.forest)
        }
    }
}

private struct ExpansionHeader: View {
    let title: Text
    let count: Int
    var countFont: Font = .footnote

    private var countLabel: Text {
        (count == 0 ? Text("Optional") : Text("\(count) selected"))
            .font(countFont)
            .foregroundColor(Theme.ink.opacity(0.72))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                title.fixedSize()
                Spacer(minLength: 0)
                countLabel.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                title
                countLabel
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ExpansionRow: View {
    let session: GameSession
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "square.3.layers.3d.top.filled").frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    ExpansionHeader(title: Text("Expansions played").font(.subheadline.weight(.semibold)),
                                    count: session.expansions.count)
                    if !session.expansions.isEmpty {
                        Text(verbatim: session.expansionNames)
                            .font(.subheadline)
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                    }
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(Theme.forest)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(minHeight: 48)
            .background(Theme.sage, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Expansions played")
        .accessibilityValue(session.expansions.isEmpty ? Text("Optional")
                             : Text("\(session.expansions.count) selected, \(session.expansionNames)"))
    }
}

struct ExpansionPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var session: GameSession
    let lookup: ExpansionLookup
    @State private var draft: ExpansionSelection
    @State private var name = ""
    @FocusState private var enteringName: Bool

    init(session: Binding<GameSession>, lookup: ExpansionLookup) {
        _session = session
        self.lookup = lookup
        _draft = State(initialValue: ExpansionSelection(session.wrappedValue.expansions))
    }

    private var catalog: [SessionExpansion] {
        (try? lookup.result?.get()) ?? []
    }

    private var detents: Set<PresentationDetent> {
        if typeSize.isAccessibilitySize { return [.large] }
        let count = draft.choices(with: catalog).count
        let height: CGFloat = count == 0 ? 340 : (count <= 2 ? 440 : 550)
        return [.height(height), .large]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ExpansionHeader(title: Text(verbatim: session.game).font(.title2.bold()).foregroundColor(Theme.forest),
                                    count: draft.selected.count, countFont: .subheadline)
                        .accessibilityAddTraits(.isHeader)
                    if session.bgdb != nil { lookupStatus }
                    let choices = draft.choices(with: catalog)
                    if !choices.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            expansionList(choices)
                            if !catalog.isEmpty { CatalogAttribution() }
                        }
                    }
                    manualEntry
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
            }
            .scrollDismissesKeyboard(.interactively)
            .foregroundStyle(Theme.ink)
            .background(Theme.cream)
            .navigationTitle("Expansions played")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        session.expansions = draft.selected
                        dismiss()
                    }
                }
            }
        }
        .tint(Theme.ink)
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var lookupStatus: some View {
        Group {
            switch lookup.result {
            case nil:
                ProgressView("Looking up expansions…")
            case .success(let rows):
                if rows.isEmpty {
                    Label("No expansions listed for this game.", systemImage: "info.circle")
                }
            case .failure(.offline):
                Label(session.expansions.isEmpty
                      ? "You’re offline. You can still add expansions by name."
                      : "You’re offline. Your saved expansions are still here.", systemImage: "wifi.slash")
            case .failure(.rateLimited):
                Label("The catalog has reached its request limit. You can still add expansions by name.",
                      systemImage: "clock")
            case .failure(.unavailable):
                Label("The catalog is unavailable. You can still add expansions by name.", systemImage: "info.circle")
            }
        }
        .font(.subheadline)
        .foregroundStyle(Theme.ink.opacity(0.75))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func expansionList(_ choices: [SessionExpansion]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        return LazyVStack(spacing: 0) {
            ForEach(choices) { expansion in
                let checked = draft.contains(expansion)
                Button {
                    draft.toggle(expansion)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(checked ? Theme.forest : Theme.ink.opacity(0.45))
                            .accessibilityHidden(true)
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                            : AnyLayout(HStackLayout(spacing: 8))
                        layout {
                            Text(verbatim: expansion.name)
                                .fontWeight(checked ? .semibold : .regular)
                                .foregroundStyle(checked ? Theme.forest : Theme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if expansion.bgdbID == nil {
                                Text("Manual").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(checked ? .isSelected : [])
                if expansion.id != choices.last?.id { Divider().padding(.leading, 50) }
            }
        }
        .background(.white.opacity(0.55), in: shape)
        .overlay { shape.strokeBorder(Theme.ink.opacity(0.09)).allowsHitTesting(false) }
    }

    private var manualEntry: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        let canAdd = draft.canAdd(name, catalog: catalog)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Add by name").font(.headline).accessibilityAddTraits(.isHeader)
            layout {
                TextField("Expansion name", text: $name)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($enteringName)
                    .submitLabel(.done)
                    .onSubmit(add)
                    .padding(13)
                    .background(.white.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.ink.opacity(0.2))
                            .allowsHitTesting(false)
                    }
                Button("Add", action: add)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.forest)
                    .frame(minWidth: 60, minHeight: 48)
                    .background(Theme.sage, in: RoundedRectangle(cornerRadius: 11))
                    .disabled(!canAdd)
                    .opacity(canAdd ? 1 : 0.4)
            }
            if !canAdd && !JournalData.gameTitleLabel(name).isEmpty {
                Text("This expansion is already listed.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func add() {
        guard draft.canAdd(name, catalog: catalog) else { return }
        draft.add(name, catalog: catalog)
        name = ""
        enteringName = false
    }
}
