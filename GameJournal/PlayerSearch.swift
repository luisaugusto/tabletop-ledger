import Foundation

/// Searches the current roster and remembers Contacts selections for one editor.
struct PlayerSearch {
    struct Contact: Equatable, Sendable {
        let id: String
        let name: String
    }

    struct Match: Identifiable, Equatable {
        enum Choice: Equatable {
            case player(Player)
            case contact(Contact, playerID: UUID?)
            case create
        }

        enum ID: Hashable {
            case player(UUID)
            case contact(String)
            case create
        }

        let choice: Choice
        let name: String
        var isInGame = false
        var connected = false

        var id: ID {
            switch choice {
            case .player(let player): .player(player.id)
            case .contact(let contact, _): .contact(contact.id)
            case .create: .create
            }
        }
    }

    private var contactPlayerIDs: [String: UUID] = [:]

    /// Contacts is nil until loading finishes. An unavailable source returns an empty list.
    func matches(query: String, players: [Player], journalPlayers: [Player],
                 inGame: Set<UUID>, contacts: [Contact]?, connected: Set<UUID> = []) -> [Match] {
        func savedMatch(_ player: Player) -> Match {
            Match(choice: .player(player), name: Self.label(for: player, in: players),
                  isInGame: inGame.contains(player.id), connected: !player.isMe && connected.contains(player.id))
        }
        let query = Self.trimmedName(query)
        if query.isEmpty {
            return journalPlayers.lazy.filter { !inGame.contains($0.id) }.prefix(3).map(savedMatch)
        }

        let playersByID = Dictionary(players.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let playersByName = Dictionary(grouping: playersByID.values) { Self.nameKey($0.name) }
        let contactsByName = Dictionary(grouping: contacts ?? []) { Self.nameKey($0.name) }
        let journalPlayerIDs = Set(journalPlayers.map(\.id))
        let linkedPlayerIDs = Set(contactPlayerIDs.values)
        var contactOnlyPlayerIDs: Set<UUID> = []

        // This is a candidate for the editor to ask about, never a sharing identity.
        func unambiguousPlayer(for contact: Contact) -> Player? {
            let name = Self.nameKey(contact.name)
            guard contactsByName[name]?.count == 1,
                  let sameNamePlayers = playersByName[name], sameNamePlayers.count == 1,
                  let player = sameNamePlayers.first, !linkedPlayerIDs.contains(player.id) else { return nil }
            return player
        }

        typealias Candidate = (match: Match, isExact: Bool)
        let contactMatches = (contacts ?? []).compactMap { contact -> Candidate? in
            let linkedPlayer = contactPlayerIDs[contact.id].flatMap { playersByID[$0] }
            // After explicit reuse, keep only the badged saved result. A mere
            // name match must never suppress a different person's contact.
            if let linkedPlayer, journalPlayerIDs.contains(linkedPlayer.id), connected.contains(linkedPlayer.id),
               linkedPlayer.name.localizedStandardContains(query) { return nil }
            guard contact.name.localizedStandardContains(query) ||
                    linkedPlayer?.name.localizedStandardContains(query) == true else {
                return nil
            }
            // A player created from Contacts has no separate played-before result yet.
            if let linkedPlayer, !journalPlayerIDs.contains(linkedPlayer.id) {
                contactOnlyPlayerIDs.insert(linkedPlayer.id)
            }
            let player = linkedPlayer ?? unambiguousPlayer(for: contact)
            let match = Match(choice: .contact(contact, playerID: player?.id),
                              name: player.map { Self.label(for: $0, in: players) } ?? contact.name,
                              isInGame: player.map {
                                  inGame.contains($0.id) && (linkedPlayer != nil || !connected.contains($0.id))
                              } ?? false)
            let isExact = Self.isExactMatch(contact.name, query: query)
                || player.map { Self.isExactMatch($0.name, query: query) } == true
            return (match, isExact)
        }

        let playerMatches = players.compactMap { player -> Candidate? in
            guard !contactOnlyPlayerIDs.contains(player.id),
                  player.name.localizedStandardContains(query) else { return nil }
            return (savedMatch(player), Self.isExactMatch(player.name, query: query))
        }
        let matches = playerMatches + contactMatches
        let resultLimit = 5
        if contacts != nil && !matches.contains(where: { $0.isExact }) {
            return matches.prefix(resultLimit - 1).map { $0.match } + [Match(choice: .create, name: query)]
        }
        guard matches.count > resultLimit else { return matches.map { $0.match } }

        // A full name must stay reachable when partial matches fill the list.
        let exactMatches = matches.filter { $0.isExact }
        let partialMatches = matches.filter { !$0.isExact }
        return (exactMatches + partialMatches).prefix(resultLimit).map { $0.match }
    }

    private static func nameKey(_ name: String) -> String {
        trimmedName(name).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func isExactMatch(_ name: String, query: String) -> Bool {
        trimmedName(name).compare(query, options: [.caseInsensitive, .diacriticInsensitive],
                                  locale: .current) == .orderedSame
    }

    func needsConfirmation(_ match: Match) -> Bool {
        guard case .contact(let contact, .some) = match.choice else { return false }
        return contactPlayerIDs[contact.id] == nil
    }

    mutating func newPlayer(for contact: Contact) -> Player {
        let player = Player(name: contact.name)
        contactPlayerIDs[contact.id] = player.id
        return player
    }

    mutating func player(for match: Match, in players: [Player]) -> Player {
        switch match.choice {
        case .player(let player):
            return player
        case .contact(let contact, let playerID):
            let id = playerID ?? contactPlayerIDs[contact.id]
            let player = id.flatMap { id in players.first { $0.id == id } } ?? Player(name: contact.name)
            contactPlayerIDs[contact.id] = player.id
            return player
        case .create:
            return Player(name: match.name)
        }
    }

    static func label(for player: Player, in players: [Player]) -> String {
        let name = trimmedName(player.name)
        let matches = players.filter { trimmedName($0.name).caseInsensitiveCompare(name) == .orderedSame }
        if matches.count > 1, let index = matches.firstIndex(where: { $0.id == player.id }) {
            return "\(name) (\(index + 1))"
        }
        return name
    }

    static func trimmedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
