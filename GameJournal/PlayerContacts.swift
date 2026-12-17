import Contacts

/// Transient suggestions for the recipient field. A contact never becomes a player
/// or part of an invitation by appearing in this list.
struct ContactEmail: Equatable, Sendable {
    let name: String?
    let label: String?
    let email: String

    static func matches(_ contacts: [Self], query: String) -> [Self] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var seen = Set<String>()
        return contacts.filter { contact in
            (contact.name?.localizedStandardContains(query) == true || contact.email.localizedStandardContains(query))
                && seen.insert(contact.email.lowercased()).inserted
        }
    }
}

struct PlayerContacts: Sendable {
    let authorization: @Sendable () -> CNAuthorizationStatus
    let requestPermission: @Sendable () async -> Void
    let fetchNames: @Sendable () -> [PlayerSearch.Contact]
    let fetchEmails: @Sendable () -> [ContactEmail]

    static let device = PlayerContacts(
        authorization: { CNContactStore.authorizationStatus(for: .contacts) },
        requestPermission: { _ = try? await CNContactStore().requestAccess(for: .contacts) },
        fetchNames: {
            read { contact in
                guard let name = name(from: contact) else { return [] }
                return [name]
            }
        },
        fetchEmails: {
            read(additionalKeys: [CNContactEmailAddressesKey, CNContactOrganizationNameKey], values: emails(from:))
        }
    )

    func needsPermission() -> Bool { authorization() == .notDetermined }

    func loadNames() async -> [PlayerSearch.Contact] { await load(fetchNames) }

    func loadEmails() async -> [ContactEmail] { await load(fetchEmails) }

    private func load<Value: Sendable>(_ fetch: @escaping @Sendable () -> [Value]) async -> [Value] {
        let task = Task.detached(priority: .userInitiated) { () -> [Value] in
            guard !Task.isCancelled, Self.canReadContacts(authorization()) else { return [] }
            return fetch()
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func canReadContacts(_ status: CNAuthorizationStatus) -> Bool {
        if #available(iOS 18.0, *), status == .limited { return true }
        return status == .authorized
    }

    private static func read<Value>(additionalKeys: [String] = [],
                                    values: @escaping (CNContact) -> [Value]) -> [Value] {
        let keys = [CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey,
                    CNContactFamilyNameKey, CNContactNicknameKey, CNContactNamePrefixKey, CNContactNameSuffixKey]
        let request = CNContactFetchRequest(keysToFetch: (keys + additionalKeys).map { $0 as CNKeyDescriptor })
        request.sortOrder = .userDefault
        var results: [Value] = []
        do {
            try CNContactStore().enumerateContacts(with: request) { contact, stop in
                guard !Task.isCancelled else {
                    stop.pointee = true
                    return
                }
                results.append(contentsOf: values(contact))
            }
        } catch {
            return []
        }
        return results
    }

    static func emails(from contact: CNContact) -> [ContactEmail] {
        guard contact.isKeyAvailable(CNContactEmailAddressesKey), !contact.emailAddresses.isEmpty else { return [] }
        var displayName = name(from: contact)?.name
        if displayName == nil, contact.isKeyAvailable(CNContactOrganizationNameKey) {
            let organization = PlayerSearch.trimmedName(contact.organizationName)
            if !organization.isEmpty { displayName = organization }
        }
        return contact.emailAddresses.compactMap { address in
            guard let email = InvitationGroup.validatedEmail(address.value as String) else { return nil }
            let label = address.label.map { raw in
                let localized = CNLabeledValue<NSString>.localizedString(forLabel: raw)
                return localized == raw ? raw : localized.localizedCapitalized
            }
            return ContactEmail(name: displayName, label: label, email: email)
        }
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
