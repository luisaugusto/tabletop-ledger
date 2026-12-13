import Contacts

struct PlayerContacts: Sendable {
    let needsPermission: @Sendable () -> Bool
    let requestPermission: @Sendable () async -> Void
    let loadNames: @Sendable () async -> [PlayerSearch.Contact]

    static let device = PlayerContacts(
        needsPermission: { CNContactStore.authorizationStatus(for: .contacts) == .notDetermined },
        requestPermission: { _ = try? await CNContactStore().requestAccess(for: .contacts) },
        loadNames: {
            await Task.detached(priority: .userInitiated) { readNames() }.value
        }
    )

    static func canReadNames(_ status: CNAuthorizationStatus) -> Bool {
        if #available(iOS 18.0, *), status == .limited { return true }
        return status == .authorized
    }

    private static func readNames() -> [PlayerSearch.Contact] {
        guard canReadNames(CNContactStore.authorizationStatus(for: .contacts)) else { return [] }

        let keys = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey,
                    CNContactFamilyNameKey, CNContactNicknameKey, CNContactNamePrefixKey, CNContactNameSuffixKey]
        let request = CNContactFetchRequest(keysToFetch: keys.map { $0 as CNKeyDescriptor })
        request.sortOrder = .userDefault
        var names: [PlayerSearch.Contact] = []
        do {
            try CNContactStore().enumerateContacts(with: request) { contact, _ in
                if let name = name(from: contact) { names.append(name) }
            }
        } catch {
            return []
        }
        return names
    }

    static func name(from contact: CNContact) -> PlayerSearch.Contact? {
        func namePart(_ key: String, _ property: KeyPath<CNContact, String>) -> String? {
            guard contact.isKeyAvailable(key) else { return nil }
            let value = PlayerSearch.trimmedName(contact[keyPath: property])
            guard value.contains(where: \.isLetter), !value.contains("@") else { return nil }
            return value
        }

        // Format personal name fields without the Contacts display fallback for unnamed cards.
        var name = PersonNameComponents()
        name.givenName = namePart(CNContactGivenNameKey, \.givenName)
        name.middleName = namePart(CNContactMiddleNameKey, \.middleName)
        name.familyName = namePart(CNContactFamilyNameKey, \.familyName)
        guard name.givenName != nil || name.middleName != nil || name.familyName != nil else {
            return namePart(CNContactNicknameKey, \.nickname).map { .init(id: contact.identifier, name: $0) }
        }
        name.namePrefix = namePart(CNContactNamePrefixKey, \.namePrefix)
        name.nameSuffix = namePart(CNContactNameSuffixKey, \.nameSuffix)

        let formatter = PersonNameComponentsFormatter()
        formatter.style = .long
        let formatted = PlayerSearch.trimmedName(formatter.string(from: name))
        guard !formatted.isEmpty else { return nil }
        return .init(id: contact.identifier, name: formatted)
    }
}
