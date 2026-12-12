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
            case contact(Contact)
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

        var id: ID {
            switch choice {
            case .player(let player): .player(player.id)
            case .contact(let contact): .contact(contact.id)
            case .create: .create
            }
        }
    }

    private var contactPlayerIDs: [String: UUID] = [:]

    /// Contacts is nil until loading finishes. An unavailable source returns an empty list.
    func matches(query: String, players: [Player], journalPlayers: [Player],
                 inGame: Set<UUID>, contacts: [Contact]?) -> [Match] {
        let query = Self.trimmedName(query)
        if query.isEmpty {
            return journalPlayers.lazy.filter { !inGame.contains($0.id) }.prefix(3).map { player in
                Match(choice: .player(player), name: Self.label(for: player, in: players))
            }
        }

        let playersByID = Dictionary(players.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var linkedPlayerIDs: Set<UUID> = []
        let contactMatches = (contacts ?? []).compactMap { contact -> Match? in
            let player = contactPlayerIDs[contact.id].flatMap { playersByID[$0] }
            guard contact.name.localizedStandardContains(query) || player?.name.localizedStandardContains(query) == true else {
                return nil
            }
            guard let player else { return Match(choice: .contact(contact), name: contact.name) }
            linkedPlayerIDs.insert(player.id)
            return Match(choice: .contact(contact), name: Self.label(for: player, in: players),
                         isInGame: inGame.contains(player.id))
        }

        let playerMatches = players.compactMap { player -> Match? in
            guard !linkedPlayerIDs.contains(player.id), player.name.localizedStandardContains(query) else { return nil }
            return Match(choice: .player(player), name: Self.label(for: player, in: players),
                         isInGame: inGame.contains(player.id))
        }
        let matches = playerMatches + contactMatches
        guard let contacts else { return matches }

        let hasExactMatch = players.contains { Self.isExactMatch($0.name, query: query) }
            || contacts.contains { Self.isExactMatch($0.name, query: query) }
        return hasExactMatch ? matches : matches + [Match(choice: .create, name: query)]
    }

    private static func isExactMatch(_ name: String, query: String) -> Bool {
        trimmedName(name).compare(query, options: [.caseInsensitive, .diacriticInsensitive],
                                  locale: .current) == .orderedSame
    }

    mutating func player(for match: Match, in players: [Player]) -> Player {
        switch match.choice {
        case .player(let player):
            return player
        case .contact(let contact):
            if let id = contactPlayerIDs[contact.id], let player = players.first(where: { $0.id == id }) {
                return player
            }
            let player = Player(name: contact.name)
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
