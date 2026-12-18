import CloudKit
import ImageIO
import UIKit

enum InvitationStatus: Equatable {
    case pending, accepted
}

struct OwnedSessionShare: Equatable {
    let id: CKRecord.ID
    var photoCount: Int?
    var connections: [OwnerConnection] = []
    var reservedEntryIDs: Set<UUID> = []
    var group: InvitationGroup?

    // A participant can accept while the owner is editing. Only the saved
    // settings participate in conflict checks and invalidate open editors.
    var invitationStatuses: [UUID: InvitationStatus] = [:]
    var settings: Self {
        var snapshot = self
        snapshot.invitationStatuses = [:]
        // A group stores the actual request bindings in its suggestions.
        // Rechecking the participants can change the derived links alone.
        if group != nil { snapshot.connections = [] }
        return snapshot
    }

    var includesPhotos: Bool { photoCount != nil }
}

/// Private input to an explicit opt-in or a refresh of an already opted-in share.
struct SessionGallerySnapshot: Equatable {
    let photos: [SessionPhoto]
    let versions: [UUID: JournalVersion]

    @MainActor init(session: GameSession, journal: JournalStore) {
        photos = session.photos
        var versions: [UUID: JournalVersion] = [:]
        for (name, version) in journal.data.sync?.versions ?? [:] {
            guard case .photo(let parent, let id) = JournalRecordKey(name: name), parent == session.id else { continue }
            versions[id] = version
        }
        self.versions = versions
    }
}

/// Stored only in the unshared source stamp. A new invitation starts with a fresh
/// grant, even when an earlier share of the same root included photos.
struct SharedGalleryGrant: Codable, Equatable {
    struct Item: Codable, Equatable {
        let localID: UUID
        let position: Int
        let version: JournalVersion?
        let token: UUID
    }

    let shareName: String
    private(set) var items: [Item] = []
    private var removed: Set<UUID> = []

    var tokens: [UUID] { items.map(\.token) }

    init(shareName: String, snapshot: SessionGallerySnapshot) {
        self.shareName = shareName
        reconcile(snapshot)
    }

    mutating func reconcile(_ snapshot: SessionGallerySnapshot) {
        // The private session can arrive before its assets. Only an explicit
        // tombstone removes a photo, and a lagging owner device cannot restore it.
        removed.formUnion(snapshot.versions.compactMap { $0.value.deleted ? $0.key : nil })
        items.removeAll { removed.contains($0.localID) }
        for photo in snapshot.photos where !removed.contains(photo.id) {
            let version = snapshot.versions[photo.id]
            if let index = items.firstIndex(where: { $0.localID == photo.id }) {
                if let prior = items[index].version {
                    guard let version, version > prior else { continue }
                } else if version == nil { continue }
                items.remove(at: index)
            }
            guard items.count < SessionPhoto.limit else { continue }
            items.append(Item(localID: photo.id, position: photo.position, version: version, token: UUID()))
        }
        items.sort {
            if $0.position != $1.position { return $0.position < $1.position }
            return $0.localID.uuidString < $1.localID.uuidString
        }
    }
}

enum SharedPhotoAsset {
    static let recordType = "LedgerSharedPhoto"
    static let field = "image"

    static func id(_ token: UUID, root: CKRecord.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "image-\(root.recordName)-\(token.uuidString)", zoneID: root.zoneID)
    }

    static func makeRecord(photo: SessionPhoto, token: UUID, root: CKRecord.ID, directory: URL) async throws -> CKRecord {
        // Redraw legacy images too. Never pass original file metadata or a
        // private asset reference to CloudKit's shared hierarchy.
        guard let image = PreparedSessionPhoto.thumbnail(photo.data, maximumDimension: PreparedSessionPhoto.maximumDimension)
        else { throw SessionPhotoError.invalid }
        let bytes = try PreparedSessionPhoto(image: image).data
        let file = directory.appending(path: token.uuidString)
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
        let child = CKRecord(recordType: recordType, recordID: id(token, root: root))
        child.parent = CKRecord.Reference(recordID: root, action: .none)
        child[field] = CKAsset(fileURL: file)
        return child
    }

    static func read(_ record: CKRecord, token: UUID, root: CKRecord.ID) async throws -> Data {
        guard record.recordType == recordType, record.recordID == id(token, root: root),
              record.parent?.recordID == root, record.allKeys() == [field],
              let file = (record[field] as? CKAsset)?.fileURL,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...SessionPhoto.maxBytes).contains(size) else { throw JournalCloudError.invalidRecord }
        let bytes = try Data(contentsOf: file)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...PreparedSessionPhoto.maximumDimension).contains(width),
              (1...PreparedSessionPhoto.maximumDimension).contains(height),
              PreparedSessionPhoto.thumbnail(bytes, maximumDimension: 64) != nil
        else { throw JournalCloudError.invalidRecord }
        return bytes
    }
}
