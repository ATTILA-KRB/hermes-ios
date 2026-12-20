import Foundation

/// Actions sur une conversation qui touchent aussi le Mac. Chacune renvoie un message d'erreur
/// lisible (nil = tout a reussi) et ne modifie l'etat local que dans les cas decrits ci-dessous.
@MainActor
enum SessionActions {
    typealias ConfigurationProvider = (String?) -> HermesConfiguration?

    static let defaultConfiguration: ConfigurationProvider = { try? AppSettings.configuration(profile: $0) }

    /// Renomme. Conversation distante : `PATCH` ; en cas d'echec le nom local est garde
    /// (`pendingTitle`) et l'erreur est dite.
    static func rename(id: UUID, to title: String, store: ConversationStore,
                       client: HermesAPIClient = HermesAPIClient(),
                       configuration: ConfigurationProvider = defaultConfiguration) async -> String? {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let conversation = store.conversation(id: id) else { return nil }
        guard let sessionID = conversation.sessionID else {
            store.setTitle(id: id, title: cleaned, pending: false)
            return nil
        }
        guard let config = configuration(conversation.profile) else {
            store.setTitle(id: id, title: cleaned, pending: true)
            return "Renommée sur cet iPhone seulement : \(HermesError.invalidBaseURL.localizedDescription)"
        }
        do {
            let saved = try await client.renameSession(id: sessionID, title: cleaned, configuration: config)
            store.setTitle(id: id, title: saved ?? cleaned, pending: false)
            return nil
        } catch {
            store.setTitle(id: id, title: cleaned, pending: true)
            return "Renommée sur cet iPhone seulement, le Mac n’a pas reçu le nom. \(HermesError.describe(error))"
        }
    }

    /// Supprime sur le Mac puis ici. Aucune suppression locale si le Mac echoue ; une session
    /// deja absente (404) compte comme supprimee. A n'appeler qu'apres confirmation explicite.
    static func deleteOnMac(id: UUID, store: ConversationStore,
                            client: HermesAPIClient = HermesAPIClient(),
                            configuration: ConfigurationProvider = defaultConfiguration) async -> String? {
        guard let conversation = store.conversation(id: id) else { return nil }
        if let sessionID = conversation.sessionID {
            guard let config = configuration(conversation.profile) else {
                return HermesError.invalidBaseURL.localizedDescription
            }
            do {
                _ = try await client.deleteSession(id: sessionID, configuration: config)
            } catch HermesError.http(status: 404, _) {
                // Deja supprimee sur le Mac.
            } catch {
                return "Suppression sur le Mac impossible, la tâche est conservée. \(HermesError.describe(error))"
            }
        }
        store.delete(ids: [id])
        return nil
    }

    /// Duplique la session sur le Mac ; la copie apparait dans la liste.
    static func fork(id: UUID, store: ConversationStore,
                     client: HermesAPIClient = HermesAPIClient(),
                     configuration: ConfigurationProvider = defaultConfiguration) async
        -> (conversation: Conversation?, error: String?) {
        guard let conversation = store.conversation(id: id), let sessionID = conversation.sessionID else {
            return (nil, "Cette tâche n’existe pas sur le Mac : rien à dupliquer.")
        }
        guard let config = configuration(conversation.profile) else {
            return (nil, HermesError.invalidBaseURL.localizedDescription)
        }
        do {
            let remote = try await client.forkSession(id: sessionID, configuration: config)
            return (store.insertFork(of: id, remote: remote), nil)
        } catch {
            return (nil, "Duplication impossible. \(HermesError.describe(error))")
        }
    }

    /// Verrouille le modele de la session sur le Mac, puis le retient ici.
    static func lockModel(id: UUID, provider: String, model: String, store: ConversationStore,
                          client: HermesAPIClient = HermesAPIClient(),
                          configuration: ConfigurationProvider = defaultConfiguration) async -> String? {
        guard let conversation = store.conversation(id: id), let sessionID = conversation.sessionID else {
            return "Cette tâche n’existe pas sur le Mac : le modèle se choisit dans la conversation."
        }
        guard let config = configuration(conversation.profile) else { return HermesError.invalidBaseURL.localizedDescription }
        do {
            let lock = try await client.lockSessionModel(id: sessionID, provider: provider, model: model, configuration: config)
            store.setLockedModel(id: id, provider: lock.provider, model: lock.model)
            return nil
        } catch {
            return "Modèle non appliqué. \(HermesError.describe(error))"
        }
    }
}

/// Libelles de la liste.
enum SessionFormat {
    /// « 0 message », « 1 message », « 2 messages » (0 est singulier en francais).
    static func messageCount(_ count: Int) -> String {
        count < 2 ? "\(count) message" : "\(count) messages"
    }
}
