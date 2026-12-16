import SwiftUI

private struct SharingPhotoGrid<Content: View>: View {
    let count: Int
    var height: CGFloat = 110
    @ViewBuilder let tile: (Int) -> Content

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 9), count: min(3, max(1, count)))
        LazyVGrid(columns: columns, spacing: 9) {
            ForEach(0..<count, id: \.self) { index in
                tile(index)
                    .frame(height: count == 1 ? height * 1.65 : height)
                    .clipShape(.rect(cornerRadius: 14))
                    .contentShape(.rect(cornerRadius: 14))
            }
        }
    }
}

struct GalleryShareOption: View {
    let photos: [SessionPhoto]
    @Binding var includePhotos: Bool
    var existing: OwnedSessionShare? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $includePhotos) {
                HStack(spacing: 10) {
                    if existing == nil { Image(systemName: "photo.stack").accessibilityHidden(true) }
                    Text("Include all photos")
                }
                .font(.headline)
                .foregroundStyle(Theme.forest)
                .fixedSize(horizontal: false, vertical: true)
            }
            .tint(Theme.forest)
            .accessibilityIdentifier("include-all-photos")
            explanation
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Theme.ink)
            if existing == nil, includePhotos {
                SharingPhotoGrid(count: photos.count, height: 80) { index in
                    PhotoTile(data: photos[index].data)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("All \(photos.count) session photos in saved order")
                .accessibilityIdentifier("invitation-photo-preview")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.white.opacity(0.76), in: .rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.forest.opacity(0.10))
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var explanation: Text {
        if includePhotos {
            switch photos.count {
            case 0: return Text("Anyone who accepts can see photos you add later.")
            case 1: return Text("Anyone who accepts can see this photo and any you add later.")
            default: return Text("Anyone who accepts can see all \(photos.count) photos and any you add later.")
            }
        }
        if let count = existing?.photoCount {
            switch count {
            case 0: return Text("New photos will stay private. Invitees can still view the recap.")
            case 1: return Text("When Ledger syncs, invitees lose access to this photo. They can still view the recap.")
            default: return Text("When Ledger syncs, invitees lose access to all \(count) photos. They can still view the recap.")
            }
        }
        return photos.count == 1
            ? Text("Turn on to share this photo and any you add later.")
            : Text("Turn on to share all \(photos.count) photos and any you add later.")
    }
}

struct ManageSessionPhotos: View {
    @Environment(SessionSharing.self) private var sharing
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var includePhotos: Bool
    @State private var saving = false
    @State private var failed = false
    let session: GameSession
    let share: OwnedSessionShare

    init(session: GameSession, share: OwnedSessionShare) {
        self.session = session
        self.share = share
        _includePhotos = State(initialValue: share.includesPhotos)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(session.game).font(.headline).foregroundStyle(Theme.forest)
                        Spacer()
                        Group {
                            if session.photos.count == 1 { Text("1 photo") }
                            else { Text("\(session.photos.count) photos") }
                        }
                        .font(.subheadline)
                        .foregroundStyle(Theme.ink.opacity(0.74))
                    }
                    if !session.photos.isEmpty {
                        SharingPhotoGrid(count: session.photos.count) { index in
                            PhotoTile(data: session.photos[index].data)
                        }
                    }
                    GalleryShareOption(photos: session.photos, includePhotos: $includePhotos, existing: share)
                        .disabled(saving)
                    Label("You can’t take back screenshots or copies saved outside the app.", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(Theme.ink.opacity(0.8))
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Theme.cream)
            .safeAreaInset(edge: .bottom) {
                Button { saving = true } label: {
                    HStack {
                        if saving { ProgressView().tint(.white) }
                        actionTitle
                    }
                    .modifier(PrimaryButton())
                }
                .disabled(saving || includePhotos == share.includesPhotos)
                .opacity(includePhotos == share.includesPhotos ? 0.5 : 1)
                .accessibilityIdentifier("apply-photo-sharing")
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Theme.cream)
            }
            .navigationTitle("Photo sharing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
            }
            .task(id: saving) {
                guard saving else { return }
                defer { saving = false }
                do {
                    try await sharing.setPhotoSharing(for: session.id, expected: share,
                                                      photos: includePhotos ? session.photos : nil)
                    dismiss()
                } catch {
                    failed = true
                    await sharing.refresh()
                }
            }
            .alert("Couldn’t update photo sharing", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your connection and reopen Photo sharing to try again.")
            }
        }
        .interactiveDismissDisabled(saving)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize.isAccessibilitySize || session.photos.count > 3 ? [.large] : [.height(485), .large])
    }

    private var actionTitle: Text {
        if !includePhotos { return Text("Stop sharing photos") }
        return session.photos.count == 1 ? Text("Share 1 photo") : Text("Share all \(session.photos.count) photos")
    }
}

struct NewSharedPhotosNotice: View {
    let photos: [SessionPhoto]
    let confirmed: Bool

    var body: some View {
        HStack(spacing: 14) {
            if let photo = photos.first {
                PhotoTile(data: photo.data).frame(width: 72, height: 76).clipShape(.rect(cornerRadius: 14))
            }
            VStack(alignment: .leading, spacing: 5) {
                Label(confirmed ? "Photo sharing is on" : "Photo sharing status unknown", systemImage: "person.2.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.forest)
                message.font(.subheadline).foregroundStyle(Theme.ink)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("new-shared-photos-notice")
    }

    private var message: Text {
        if !confirmed {
            return Text("If photo sharing is on, accepted invitees will see new photos after you save. Notes stay private.")
        }
        return photos.count == 1
            ? Text("People who accept your invitation can see this new photo after you save. Your notes stay private.")
            : Text("People who accept your invitation can see all \(photos.count) new photos after you save. Your notes stay private.")
    }
}

struct ReceivedGalleryView: View {
    private struct Selection: Identifiable { let id: UUID }

    let gallery: ReceivedGallery
    let offline: Bool
    @State private var selection: Selection?

    var body: some View {
        let tokens = gallery.tokens
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Session photos").font(.headline).foregroundStyle(Theme.forest).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(gallery.images.count) of \(gallery.tokens.count) available")
                    .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.74))
                    .accessibilityIdentifier("shared-photo-count")
            }
            SharingPhotoGrid(count: tokens.count) { index in
                tile(tokens[index], number: index + 1)
            }
            if gallery.images.count < gallery.tokens.count {
                if offline {
                    Label {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("You’re offline").fontWeight(.semibold).foregroundStyle(Theme.forest)
                            offlineMessage
                                .foregroundStyle(Theme.ink)
                        }
                    } icon: {
                        Image(systemName: "wifi.slash").foregroundStyle(Theme.forest)
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(Theme.sage.opacity(0.76), in: .rect(cornerRadius: 18))
                } else if !gallery.failed.isEmpty {
                    Button("Retry unavailable photos", systemImage: "arrow.clockwise") { gallery.retry() }
                        .frame(minHeight: 44)
                }
            }
        }
        .fullScreenCover(item: $selection) { selected in
            SessionPhotoBrowser(gallery: gallery, firstID: selected.id)
        }
    }

    private var offlineMessage: Text {
        let slots = gallery.tokens.indices
        let ready = slots.filter { gallery.images[gallery.tokens[$0]] != nil }.map { String($0 + 1) }
        let missing = slots.filter { gallery.images[gallery.tokens[$0]] == nil }.map { String($0 + 1) }
        if ready.isEmpty {
            return missing.count == 1
                ? Text("Ledger will retry this photo when you reconnect.")
                : Text("Ledger will retry all \(missing.count) photos when you reconnect.")
        }
        let available = ready.count == 1 ? "photo \(ready[0])" : "photos \(ready.formatted(.list(type: .and)))"
        let pending = missing.count == 1 ? "photo \(missing[0])" : "photos \(missing.formatted(.list(type: .and)))"
        return Text("You can still open \(available). Ledger will retry \(pending) when you reconnect.")
    }

    @ViewBuilder private func tile(_ token: UUID, number: Int) -> some View {
        if let bytes = gallery.images[token] {
            Button { selection = Selection(id: token) } label: {
                PhotoTile(data: bytes, maximumDimension: gallery.tokens.count == 1 ? 1000 : 400)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Photo \(number)")
            .accessibilityIdentifier("shared-photo-\(number)")
        } else {
            ZStack {
                Theme.sage
                if offline || gallery.failed.contains(token) {
                    VStack(spacing: 8) {
                        Image(systemName: offline ? "icloud.slash" : "exclamationmark.icloud").font(.title2)
                        Text(offline ? "Offline" : "Unavailable").font(.caption)
                    }
                    .foregroundStyle(Theme.forest)
                } else {
                    ProgressView().accessibilityLabel("Loading photo \(number)")
                }
            }
        }
    }
}
