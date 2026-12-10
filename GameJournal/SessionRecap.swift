import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct SessionRecap: Identifiable {
    struct Row: Identifiable {
        let id: UUID
        let name: String
        let score: String
        let isWinner: Bool

        var hasScore: Bool { !score.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    let id = UUID()
    let game: String
    let rows: [Row]
    let photo: UIImage?
    let winnerCount: Int

    var winnerLabel: String { winnerCount > 1 ? "Co-winner" : "Winner" }

    @MainActor
    init(session: GameSession, store: JournalStore) {
        game = session.game
        rows = session.entries.map { entry in
            Row(id: entry.id, name: store.name(entry.playerID), score: entry.score, isWinner: entry.isWinner)
        }
        photo = session.photo.flatMap { UIImage(data: $0) }
        winnerCount = rows.filter(\.isWinner).count
    }

    func accessibilitySummary(includesPhoto: Bool) -> String {
        var parts = [game]
        for row in rows {
            parts.append(row.name)
            parts.append(row.hasScore ? row.score : "No score")
            if row.isWinner { parts.append(winnerLabel) }
        }
        if winnerCount == 0 { parts.append("No winner recorded") }
        parts.append(includesPhoto ? "Session photo included" : "Session photo excluded")
        return parts.joined(separator: ". ")
    }
}

struct SessionRecapSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var preview: RecapRendering
    private let recap: SessionRecap

    init(recap: SessionRecap) {
        self.recap = recap
        _preview = State(initialValue: RecapRendering(recap: recap, includePhoto: false))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                GeometryReader { area in
                    ScrollView {
                        if let output = preview.output {
                            Image(uiImage: output.image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(.rect(cornerRadius: 18))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 18)
                                        .strokeBorder(Theme.forest.opacity(0.12))
                                }
                                .shadow(color: Theme.ink.opacity(0.12), radius: 15, y: 7)
                                .accessibilityLabel(recap.accessibilitySummary(includesPhoto: preview.includesPhoto))
                                .accessibilityIdentifier("recap-preview-image")
                                .frame(minHeight: max(0, area.size.height - 40))
                                .padding(20)
                        } else {
                            ContentUnavailableView("Preview unavailable", systemImage: "photo.badge.exclamationmark")
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }

                controls
            }
            .background(RecapPalette.canvas)
            .navigationTitle("Share recap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(RecapPalette.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("close-recap-preview")
                }
            }
        }
        .tint(Theme.forest)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 13) {
            if recap.photo != nil {
                Toggle(isOn: photoSelection) {
                    Label("Include session photo", systemImage: "photo")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.forest)
                }
                .accessibilityIdentifier("include-session-photo")
            }

            Text("Notes and ratings stay in your journal.")
                .font(.footnote)
                .foregroundStyle(Theme.ink.opacity(0.76))

            if let output = preview.output {
                ShareLink(item: output.item, preview: SharePreview(recap.game, image: Image(uiImage: output.image))) {
                    Label("Share image", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(RecapPalette.rust, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share-recap-image")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecapPalette.paper)
        .overlay(alignment: .top) { Divider() }
    }

    private var photoSelection: Binding<Bool> {
        Binding {
            preview.includesPhoto
        } set: { includePhoto in
            preview = RecapRendering(recap: recap, includePhoto: includePhoto)
        }
    }
}

struct RecapRendering {
    let includesPhoto: Bool
    let output: (image: UIImage, item: RecapPNG)?

    @MainActor
    init(recap: SessionRecap, includePhoto: Bool) {
        let photo = includePhoto ? recap.photo : nil
        includesPhoto = photo != nil
        let renderer = ImageRenderer(content: ForestRecapCard(recap: recap, photo: photo))
        renderer.scale = 3
        if let image = renderer.uiImage, let png = image.pngData() {
            output = (image, RecapPNG(data: png))
        } else {
            output = nil
        }
    }
}

struct RecapPNG: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
    }
}

private enum RecapPalette {
    static let canvas = Color(red: 0.95, green: 0.93, blue: 0.87)
    static let paper = Color(red: 0.99, green: 0.97, blue: 0.92)
    static let rust = Color(red: 0.57, green: 0.24, blue: 0.14)
    static let trophy = Color(red: 0.38, green: 0.27, blue: 0.09)
}

private struct ForestRecapCard: View {
    let recap: SessionRecap
    let photo: UIImage?

    var body: some View {
        VStack(spacing: 0) {
            forestHeader
            if let photo { photoStrip(photo) }
            scoreboard
        }
        .frame(width: 400)
        .background(RecapPalette.paper)
        .environment(\.colorScheme, .light)
    }

    private var forestHeader: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("Session recap", systemImage: "dice")
                .font(.system(size: 12, weight: .semibold))
                .tracking(2)
                .textCase(.uppercase)
                .foregroundStyle(Theme.sage)
            Text(recap.game)
                .font(.system(size: 39, weight: .semibold, design: .serif))
                .foregroundStyle(RecapPalette.paper)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.vertical, 23)
        .background(alignment: .trailing) {
            ZStack(alignment: .trailing) {
                Theme.forest
                ForEach(0..<3) { index in
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(Theme.sage.opacity(0.17), lineWidth: 1)
                        .frame(width: 100 + CGFloat(index) * 20, height: 100 + CGFloat(index) * 20)
                        .rotationEffect(.degrees(35))
                        .offset(x: 31, y: -14)
                }
            }
            .clipped()
        }
    }

    private func photoStrip(_ image: UIImage) -> some View {
        Color.clear
            .frame(height: 133)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
    }

    private var scoreboard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Players")
                Spacer()
                Text("Score")
            }
            .font(.system(size: 11, weight: .bold))
            .tracking(1.8)
            .textCase(.uppercase)
            .foregroundStyle(Theme.forest.opacity(0.82))
            .padding(.horizontal, 10)
            .padding(.bottom, 9)

            ForEach(recap.rows) { row in
                scoreRow(row)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background {
                        if row.isWinner {
                            RoundedRectangle(cornerRadius: 9).fill(Theme.sage.opacity(0.62))
                        }
                    }
                    .padding(.bottom, row.isWinner ? 4 : 0)
            }

            if recap.winnerCount == 0 {
                Text("No winner recorded")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.ink.opacity(0.72))
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 19)
        .padding(.bottom, 16)
    }

    private func scoreRow(_ row: SessionRecap.Row) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if row.isWinner {
                    Label(recap.winnerLabel, systemImage: "trophy.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(RecapPalette.trophy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(row.hasScore ? row.score : "—")
                .font(.system(size: 24, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(row.hasScore ? Theme.forest : Theme.ink.opacity(0.60))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 68, alignment: .trailing)
        }
    }
}
