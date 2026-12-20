import Foundation

/// Ligne dense de l'onglet Bots : un bot, son etat, son dernier echange.
struct BotSummary: Identifiable, Equatable {
    /// Profil du bot (nil : bot principal).
    var profile: String?
    var name: String
    /// Etat de la derniere tache du bot ; nil si aucune.
    var state: TaskState?
    /// Passerelle du bot sur le Mac (proxy de gestion) ; nil si inconnue.
    var gatewayRunning: Bool?
    var lastActivity: Date?
    var preview: String
    var unread: Int
    /// Conversation a ouvrir : Bot Chat si present, sinon la plus recente.
    var conversationID: UUID?

    var id: String { profile ?? "default" }

    /// `gateways` : passerelle en marche par bot (cle `default` pour le principal).
    /// Une ligne par bot (principal en tete), triees par activite recente puis par nom.
    /// `unread` est fourni par l'appelant (`ReadMarkers.unreadCount`).
    static func rows(bots: [Bot], conversations: [Conversation], gateways: [String: Bool] = [:],
                     unread: (String?) -> Int) -> [BotSummary] {
        let entries: [(String?, String)] = [(nil, Bot.principalName)] + bots.map { ($0.profile, $0.name) }
        let rows = entries.map { profile, name -> BotSummary in
            let own = conversations.filter { $0.profile == profile }
            let chat = own.first(where: \.isBotChat)
            let latest = own.max { $0.updatedAt < $1.updatedAt }
            let target = chat ?? latest
            return BotSummary(profile: profile, name: name, state: latest?.state,
                              gatewayRunning: gateways[profile ?? "default"],
                              lastActivity: latest?.updatedAt, preview: preview(of: latest),
                              unread: unread(profile), conversationID: target?.id)
        }
        return rows.enumerated().sorted { lhs, rhs in
            // Principal en tete, puis le plus recent ; l'ordre d'origine departage.
            if lhs.element.profile == nil { return true }
            if rhs.element.profile == nil { return false }
            switch (lhs.element.lastActivity, rhs.element.lastActivity) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// Premiere ligne utile du dernier message, sans marqueurs Markdown evidents.
    static func preview(of conversation: Conversation?) -> String {
        guard let message = conversation?.messages.last(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return "" }
        let line = message.text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") } ?? ""
        let cleaned = line.drop { "#>-*+ ".contains($0) }.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        let text = cleaned.isEmpty ? line : cleaned
        return (message.role == .user ? "Toi : " : "") + (text.count > 120 ? String(text.prefix(120)) + "…" : text)
    }
}
