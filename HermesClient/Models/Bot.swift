import Foundation

/// Bot Hermes : un profil du Mac (ex. `main`), servi par le meme gateway sous `/p/<profil>/`.
/// Chaque bot a ses conversations, sa memoire et sa propre cle d'API (`API_SERVER_KEY` du profil).
struct Bot: Identifiable, Codable, Equatable, Hashable {
    /// Nom du profil sur le Mac : prefixe `/p/<profil>/` des requetes et identifiant du bot.
    var profile: String
    /// Nom affiche (ex. « Main »).
    var name: String

    var id: String { profile }

    /// Titre de la conversation principale d'un bot sur le Mac (desktop : « Bot Chat »).
    static let botChatTitle = "Bot Chat"

    /// Profil nettoye (minuscules, sans espaces), ou nil s'il n'est pas un nom de profil Hermes.
    static func normalizedProfile(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value != "default", value.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}$"#, options: .regularExpression) != nil
        else { return nil }
        return value
    }

    /// Libelle d'un bot (nil : bot principal).
    static func label(for profile: String?, in bots: [Bot]) -> String {
        guard let profile else { return principalName }
        return bots.first { $0.profile == profile }?.name ?? profile
    }

    static let principalName = "Principal"

    /// Bots enregistres (`AppSettings.botsKey`), lus depuis un `@AppStorage`.
    static func decode(_ data: Data?) -> [Bot] {
        guard let data, let bots = try? JSONDecoder().decode([Bot].self, from: data) else { return [] }
        return bots
    }
}

/// Filtre de la liste des taches : tous les bots, le bot principal ou un bot donne.
/// Stocke sous forme de texte (`""` tous, `"default"` principal, sinon le profil).
enum BotFilter: Equatable, Hashable {
    case all
    case principal
    case bot(String)

    init(storage: String) {
        switch storage {
        case "": self = .all
        case "default": self = .principal
        default: self = .bot(storage)
        }
    }

    var storage: String {
        switch self {
        case .all: ""
        case .principal: "default"
        case let .bot(profile): profile
        }
    }

    /// Bot qui recoit une nouvelle tache : le bot filtre, sinon le principal.
    var newTaskProfile: String? {
        if case let .bot(profile) = self { return profile }
        return nil
    }

    /// Titre de la liste pour ce filtre.
    func title(bots: [Bot]) -> String {
        switch self {
        case .all: "Tâches"
        case .principal: Bot.principalName
        case let .bot(profile): Bot.label(for: profile, in: bots)
        }
    }

    func includes(_ conversation: Conversation) -> Bool {
        switch self {
        case .all: true
        case .principal: conversation.profile == nil
        case let .bot(profile): conversation.profile == profile
        }
    }
}
