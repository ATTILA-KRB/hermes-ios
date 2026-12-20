import Foundation

struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var updatedAt = Date()
    var messages: [ChatMessage] = []
    /// Numero de tache, attribue une fois par le magasin et jamais reutilise.
    var number: Int?
    /// Projet de rattachement (aucun par defaut).
    var projectID: UUID?
    /// Session du Mac qui porte l'historique (`session_id` des runs). Absente des conversations
    /// d'avant la synchro, qui renvoient leur historique a chaque message.
    var sessionID: String?
    /// Origine sur le Mac (`local`, `desktop`, `gui`…) d'une conversation importee ; nil si creee ici.
    var source: String?
    /// Nombre de messages de la session au dernier import, et fil a recharger a l'ouverture.
    var remoteMessageCount: Int?
    var needsReload: Bool?
    /// Bot (profil du Mac) de la conversation ; nil pour le bot principal.
    var profile: String?
    /// Modele verrouille pour cette session sur le Mac (`POST /api/sessions/{id}/model`) ; nil sinon.
    var lockedModel: String?
    var lockedProvider: String?
    /// Titre choisi ici que le Mac n'a pas encore confirme (reseau en echec) : la synchro ne l'ecrase pas.
    var pendingTitle: String?

    static let untitled = "Nouvelle tâche"

    /// Conversation commencee hors de l'app (desktop, terminal du Mac).
    var isFromMac: Bool { source != nil }

    /// Identifiants de sessions du Mac deja representes par cette conversation :
    /// sa session et les runs lances depuis l'app (un run sans `session_id` cree sa propre session).
    var knownSessionIDs: Set<String> {
        var ids = Set(messages.compactMap(\.runID))
        if let sessionID { ids.insert(sessionID) }
        return ids
    }

    /// Cles de masquage des sessions apres suppression : un numero de session n'est unique
    /// qu'au sein d'un bot, d'ou le prefixe du profil (aucun pour le principal, comme avant).
    var hiddenSessionKeys: Set<String> {
        Set(knownSessionIDs.map { Self.hiddenKey(sessionID: $0, profile: profile) })
    }

    static func hiddenKey(sessionID: String, profile: String?) -> String {
        profile.map { "\($0)/\(sessionID)" } ?? sessionID
    }

    /// Conversation principale d'un bot (« Bot Chat » sur le desktop), epinglee en tete.
    var isBotChat: Bool { profile != nil && isFromMac && title == Bot.botChatTitle }

    /// Etat de la tache : celui de la derniere reponse de l'agent.
    var state: TaskState {
        messages.last(where: { $0.role == .assistant })?.state ?? .done
    }

    /// Modele de la derniere reponse (absent des anciennes sauvegardes).
    var model: String? {
        messages.last(where: { $0.role == .assistant })?.model
    }

    /// Modele affiche : le verrou choisi, sinon celui de la derniere reponse.
    var displayModel: String? { lockedModel ?? model }

    /// Nombre de messages affiche : celui du Mac pour une session distante, sinon celui du fil local.
    var displayedMessageCount: Int { max(messages.count, remoteMessageCount ?? 0) }

    /// Titre tire du premier message de l'utilisateur, sur une ligne.
    static func title(for messages: [ChatMessage]) -> String {
        guard let first = messages.first(where: { $0.role == .user }) else { return untitled }
        let line = first.text
            .split(whereSeparator: \.isNewline)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !line.isEmpty else { return untitled }
        return line.count > 60 ? String(line.prefix(60)) + "…" : line
    }
}
