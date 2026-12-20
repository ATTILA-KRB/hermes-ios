import Foundation

/// Reperes de lecture locaux (jamais envoyes au Mac) : derniere consultation d'un bot, dernier
/// evenement vu d'une salle. Servent aux pastilles « non lus » des onglets Bots et Salles.
///
/// Premier lancement : un repere absent est initialise a l'etat courant (`seed`), pour ne pas
/// afficher tout l'historique existant comme non lu.
@MainActor
final class ReadMarkers: ObservableObject {
    static let shared = ReadMarkers()
    static let storageKey = "hermes.readMarkers"

    /// Date de derniere consultation par bot (cle `botKey`) en secondes depuis 1970.
    @Published private(set) var botSeen: [String: Double]
    /// Dernier numero d'evenement vu par salle (cle `GroupRoom.id`).
    @Published private(set) var roomSeen: [String: Int]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.dictionary(forKey: Self.storageKey)
        botSeen = stored?["bots"] as? [String: Double] ?? [:]
        roomSeen = stored?["rooms"] as? [String: Int] ?? [:]
    }

    /// Cle d'un bot ; le bot principal (nil) est `default`.
    static func botKey(_ profile: String?) -> String { profile ?? "default" }

    // MARK: - Bots

    /// Conversations du bot dont la derniere reponse est posterieure a la derniere consultation.
    /// Une reponse en cours de streaming et un message envoye ici ne comptent pas.
    func unreadCount(profile: String?, in conversations: [Conversation]) -> Int {
        guard let seen = botSeen[Self.botKey(profile)] else { return 0 }
        return conversations.filter { conversation in
            conversation.profile == profile
                && conversation.updatedAt.timeIntervalSince1970 > seen
                && conversation.messages.last?.role == .assistant
                && conversation.messages.last?.isStreaming == false
        }.count
    }

    func markSeen(profile: String?, at date: Date = Date()) {
        botSeen[Self.botKey(profile)] = date.timeIntervalSince1970
        save()
    }

    /// Initialise les bots sans repere (premiere apparition).
    func seed(profiles: [String?], at date: Date = Date()) {
        var changed = false
        for profile in profiles where botSeen[Self.botKey(profile)] == nil {
            botSeen[Self.botKey(profile)] = date.timeIntervalSince1970
            changed = true
        }
        if changed { save() }
    }

    // MARK: - Salles

    /// Evenements apparus depuis la derniere visite (techniques compris : indicateur, pas decompte exact).
    func hasUnread(room: GroupRoom) -> Bool {
        guard let seen = roomSeen[room.id] else { return false }
        return room.latestSeq > seen
    }

    func markSeen(room: GroupRoom, seq: Int) {
        guard seq > (roomSeen[room.id] ?? -1) else { return }
        roomSeen[room.id] = seq
        save()
    }

    func seed(rooms: [GroupRoom]) {
        var changed = false
        for room in rooms where roomSeen[room.id] == nil {
            roomSeen[room.id] = room.latestSeq
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        defaults.set(["bots": botSeen, "rooms": roomSeen], forKey: Self.storageKey)
    }
}
