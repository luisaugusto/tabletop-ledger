import Foundation

/// Stored only in the owner's unshared source record. Each guest has a separate
/// hierarchy, so even inspecting a shared root can't reveal another suggestion.
struct InvitationGroup: Codable, Equatable {
    // Keep a whole gallery replacement (old and new children for every guest)
    // and its private source in one conflict-checked CloudKit transaction.
    static let limit = 20

    struct Binding: Codable, Equatable {
        let shareName: String
        let recipientKey: String
    }

    struct Guest: Identifiable, Codable, Equatable {
        let id: UUID
        let email: String
        fileprivate(set) var suggestion: SessionShareDraft.Nomination?
        fileprivate(set) var binding: Binding?

        // The private share binding identifies the invitee, even when two
        // suggestions have identical names. View-only guests have no nomination.
        var nomination: SessionShareDraft.Nomination? {
            guard let binding, var nomination = suggestion else { return nil }
            nomination.recipient = binding.recipientKey
            return nomination
        }

        func row(in session: GameSession) -> Int? {
            guard let suggestion else { return nil }
            return session.entries.firstIndex {
                $0.id == suggestion.entryID && $0.playerID == suggestion.playerID
            }
        }

        func recap(from preview: SharedSessionRecap, session: GameSession) -> SharedSessionRecap {
            var recap = preview
            recap.proposal = nil
            recap.connectionOffer = nil
            if let binding, let suggestion, let row = row(in: session) {
                recap.proposal = .init(id: suggestion.id, row: row, recipient: binding.recipientKey)
                recap.connectionOffer = suggestion.connection?.offer
            }
            return recap
        }
    }

    enum Problem: LocalizedError {
        case invalidAddress, duplicate, unresolved, reserved, full

        var errorDescription: String? {
            switch self {
            case .invalidAddress: "Enter the email address for the guest’s Apple Account."
            case .duplicate: "Use a different Apple Account for each guest."
            case .unresolved: "iCloud couldn’t verify every guest. Check their Apple Account email addresses and try again."
            case .reserved: "Another guest already has this player. Choose a different row or View only."
            case .full: "You can invite up to \(InvitationGroup.limit) guests in a group."
            }
        }
    }

    private(set) var guests: [Guest] = []

    // Use the same syntax check for typing, contact addresses and the final Add.
    // Only the existing invitation flow verifies the account with iCloud.
    static func validatedEmail(_ address: String) -> String? {
        let email = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.utf8.count <= 254 else { return nil }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let local = parts[0]
        let domain = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard !local.isEmpty, local.utf8.count <= 64, !local.hasPrefix("."), !local.hasSuffix("."),
              !local.contains(".."), local.unicodeScalars.allSatisfy(localCharacters.contains),
              domain.count >= 2, domain.last?.contains(where: \.isLetter) == true,
              domain.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                      && label.unicodeScalars.allSatisfy(domainCharacters.contains)
              }) else { return nil }
        return email
    }

    private static let domainCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
    private static let localCharacters = domainCharacters.union(CharacterSet(charactersIn: ".!#$%&'*+/=?^_`{|}~"))

    mutating func add(_ address: String) throws {
        guard let email = Self.validatedEmail(address) else { throw Problem.invalidAddress }
        guard !guests.contains(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame }) else {
            throw Problem.duplicate
        }
        guard guests.count < Self.limit else { throw Problem.full }
        guests.append(Guest(id: UUID(), email: email))
    }

    mutating func bind(_ binding: Binding, to guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest), guest.binding == nil,
              !guests.contains(where: { $0.binding?.shareName == binding.shareName }) else {
            throw JournalCloudError.conflict
        }
        guests[index].binding = binding
    }

    mutating func setConnection(_ connection: ConnectionBinding?, for guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest), guest.nomination != nil else {
            throw JournalCloudError.conflict
        }
        guests[index].suggestion?.connection = connection
    }

    func reservation(for entry: Entry, except guest: Guest) -> Guest? {
        guests.first { $0.id != guest.id && $0.suggestion?.entryID == entry.id }
    }

    mutating func suggest(_ entry: Entry?, to guest: Guest, session: GameSession, ownerID: UUID) throws {
        guard let index = guests.firstIndex(of: guest) else { throw JournalCloudError.conflict }
        guard let entry else {
            guests[index].suggestion = nil
            return
        }
        guard entry.playerID != ownerID, session.entries.contains(entry) else { throw JournalCloudError.conflict }
        guard reservation(for: entry, except: guest) == nil else { throw Problem.reserved }
        if guest.suggestion?.entryID == entry.id && guest.suggestion?.playerID == entry.playerID { return }
        // Corrections, including changing back to a prior row, require fresh consent.
        guests[index].suggestion = .init(id: UUID(), entryID: entry.id, playerID: entry.playerID)
    }

    mutating func remove(_ guest: Guest) throws {
        guard let index = guests.firstIndex(of: guest) else { throw JournalCloudError.conflict }
        guests.remove(at: index)
    }

    mutating func reconcile(session: GameSession, ownerID: UUID) {
        for index in guests.indices {
            if guests[index].row(in: session) == nil || guests[index].suggestion?.playerID == ownerID {
                guests[index].suggestion = nil
            }
        }
    }

    func validate(session: GameSession, ownerID: UUID) throws {
        guard guests.count <= Self.limit, Set(guests.map(\.id)).count == guests.count,
              Set(guests.map { $0.email.lowercased() }).count == guests.count else { throw Problem.duplicate }
        let entries = guests.compactMap { $0.suggestion?.entryID }
        guard Set(entries).count == entries.count else { throw Problem.reserved }
        for guest in guests where guest.suggestion != nil {
            guard guest.row(in: session) != nil, guest.suggestion?.playerID != ownerID else {
                throw JournalCloudError.conflict
            }
        }
    }
}
