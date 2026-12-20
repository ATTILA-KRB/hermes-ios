import Foundation

/// Recherche dans l'historique hors du thread principal : l'instantane (titres et textes) est
/// copie sur le thread principal, la comparaison tourne en tache detachee et annulable.
enum SessionSearch {
    struct Entry: Sendable {
        let id: UUID
        let title: String
        let number: String?
        let texts: [String]

        init(_ conversation: Conversation) {
            id = conversation.id
            title = conversation.title
            number = conversation.number.map { String(format: "%04d", $0) }
            texts = conversation.messages.map(\.text)
        }
    }

    /// Identifiants des conversations dont le titre, le numero ou un message contient `query`
    /// (sans casse ni accents) ; requete vide = toutes. Synchrone : pour les tests et `search`.
    static func matchingIDs(_ entries: [Entry], query: String) -> Set<UUID> {
        matching(entries, query: query, cancellable: false) ?? []
    }

    /// Recherche asynchrone ; nil si annulee (nouvelle frappe).
    static func search(_ entries: [Entry], query: String) async -> Set<UUID>? {
        await Task.detached(priority: .userInitiated) {
            matching(entries, query: query, cancellable: true)
        }.value
    }

    private static func matching(_ entries: [Entry], query: String, cancellable: Bool) -> Set<UUID>? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return Set(entries.map(\.id)) }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var result = Set<UUID>()
        for entry in entries {
            if cancellable, Task.isCancelled { return nil }
            if entry.title.range(of: needle, options: options) != nil
                || entry.number?.contains(needle) == true
                || entry.texts.contains(where: { $0.range(of: needle, options: options) != nil }) {
                result.insert(entry.id)
            }
        }
        return result
    }
}
