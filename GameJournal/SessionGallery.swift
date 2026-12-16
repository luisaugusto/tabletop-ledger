import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PreparedSessionPhoto: Transferable {
    static let maximumDimension = 1_600
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { transfer in
            try Self(file: transfer.file)
        }
    }

    init(file: URL) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = Self.thumbnail(source, maximumDimension: Self.maximumDimension) else {
            throw SessionPhotoError.invalid
        }
        try self.init(image: image)
    }

    init(image: UIImage) throws {
        let longestSide = max(image.size.width, image.size.height)
        guard longestSide.isFinite, longestSide > 0 else { throw SessionPhotoError.invalid }
        let scale = min(1, CGFloat(Self.maximumDimension) / longestSide)
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()),
                          height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        // Redraw into a fresh JPEG so source metadata and auxiliary image data stay out of the journal.
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        for quality: CGFloat in [0.8, 0.6, 0.4] {
            if let jpeg = rendered.jpegData(compressionQuality: quality), jpeg.count <= SessionPhoto.maxBytes {
                data = jpeg
                return
            }
        }
        throw SessionPhotoError.invalid
    }

    static func thumbnail(_ data: Data, maximumDimension: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, maximumDimension: maximumDimension)
    }

    private static func thumbnail(_ source: CGImageSource, maximumDimension: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            .map { UIImage(cgImage: $0) }
    }
}

struct SessionGallery: View {
    private struct Preview: Identifiable {
        let id: UUID
        let photos: [SessionPhoto]
    }

    @State private var preview: Preview?
    let photos: [SessionPhoto]
    var coverID: UUID?
    var setCover: ((UUID) -> Void)?
    var remove: ((UUID) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    title.fixedSize(horizontal: true, vertical: false)
                    Spacer()
                    count.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    count
                }
            }
            if remove == nil, photos.count == 1, let photo = photos.first {
                tile(photo, index: 0, large: true)
            } else if !photos.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                            tile(photo, index: index).frame(width: 104)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("session-photo-strip")
            }
        }
        .fullScreenCover(item: $preview) { preview in
            SessionPhotoBrowser(photos: preview.photos, firstID: preview.id)
        }
    }

    private var title: some View {
        Text("Session photos").font(.headline).accessibilityAddTraits(.isHeader)
    }

    private var count: some View {
        Group {
            if photos.isEmpty { Text("Optional") }
            else { Text("\(photos.count) attached") }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("session-photo-count")
    }

    private func tile(_ photo: SessionPhoto, index: Int, large: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: large ? 22 : 13)
        let isMain = photo.id == coverID
        return ZStack(alignment: .topTrailing) {
            Button { preview = Preview(id: photo.id, photos: photos) } label: {
                PhotoTile(data: photo.data, maximumDimension: large ? 1_280 : 400)
                    .frame(height: large ? 230 : 104)
                    .frame(maxWidth: .infinity)
                    .clipShape(shape)
                    .overlay(alignment: .bottomLeading) {
                        if isMain {
                            Text("Main")
                                .font(.caption.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(Theme.cream)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Theme.forest, in: Capsule())
                                .padding(6)
                        }
                    }
                    .contentShape(shape)
            }
            .accessibilityLabel("Photo \(index + 1)")
            .accessibilityIdentifier("session-photo-\(photo.id.uuidString)")
            .accessibilityAddTraits(isMain ? .isSelected : [])

            if let setCover, let remove {
                Menu {
                    Button(isMain ? "Currently the Main Image" : "Set as Main Image",
                           systemImage: isMain ? "checkmark" : "photo") {
                        setCover(photo.id)
                    }
                    .disabled(isMain)
                    Button("Delete Image", systemImage: "trash", role: .destructive) {
                        remove(photo.id)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 28, height: 28)
                        .background(.regularMaterial, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Actions for photo \(index + 1)")
                .accessibilityValue(isMain ? Text("Main image") : Text(""))
            }
        }
        .buttonStyle(.plain)
    }
}

struct SessionPhotoBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID
    private let localPhotos: [SessionPhoto]
    private let gallery: ReceivedGallery?

    init(photos: [SessionPhoto], firstID: UUID) {
        localPhotos = photos
        gallery = nil
        _selected = State(initialValue: firstID)
    }

    init(gallery: ReceivedGallery, firstID: UUID) {
        localPhotos = []
        self.gallery = gallery
        _selected = State(initialValue: firstID)
    }

    var body: some View {
        // Never retain a snapshot of a received gallery past an access change.
        let photos = gallery?.available ?? localPhotos
        let page = SessionPhotoPage(photos: photos, selected: selected)
        NavigationStack {
            VStack(spacing: 0) {
                TabView(selection: $selected) {
                    ForEach(photos) { photo in
                        Group {
                            if let image = UIImage(data: photo.data) {
                                Image(uiImage: image).resizable().scaledToFit()
                            } else {
                                ContentUnavailableView("Photo unavailable", systemImage: "photo.badge.exclamationmark")
                            }
                        }
                        .tag(photo.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .accessibilityIdentifier("session-photo-pages")

                if page.showsControls {
                    HStack {
                        pageButton("Previous photo", symbol: "chevron.left", target: page.previousID)
                        Spacer()
                        pageButton("Next photo", symbol: "chevron.right", target: page.nextID)
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 8)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("\(page.number) of \(photos.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .tint(.white)
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: gallery?.tokens) { _, _ in dismiss() }
    }

    private func pageButton(_ title: LocalizedStringKey, symbol: String, target: UUID?) -> some View {
        Button {
            guard let target else { return }
            withAnimation { selected = target }
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.15), in: Circle())
                .foregroundStyle(.white)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .opacity(target == nil ? 0.4 : 1)
    }
}
