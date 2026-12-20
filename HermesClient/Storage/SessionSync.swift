import Foundation

/// Synchro de la liste des taches avec les conversations du Mac (`GET /api/sessions`).
///
/// Sens unique pour la liste : le Mac est la reference pour ses sessions (titre, activite,
/// nombre de messages) ; l'app n'y ecrit qu'en y envoyant des messages (`POST /v1/runs`
/// avec `session_id`). Une suppression dans l'app ne supprime rien sur le Mac.
@MainActor
enum SessionSync {
    private static var inFlight: Task<Void, Never>?
    /// Derniere synchro reussie, pour ne pas solliciter le Mac a chaque apparition d'ecran.
    private(set) static var lastSuccess: Date?

    /// Remet l'intervalle a zero (tests, changement d'adresse).
    static func resetLastSuccess() { lastSuccess = nil }

    /// Bots synchronises : le principal (nil) puis chaque bot des reglages.
    static func profiles(defaults: UserDefaults = .standard) -> [String?] {
        [nil] + AppSettings.bots(defaults: defaults).map(\.profile)
    }

    /// Lance une synchro, sauf si une autre est en cours ou si la derniere date de moins de
    /// `minimumInterval` secondes. Attend sa fin.
    static func refresh(store: ConversationStore, minimumInterval: TimeInterval = 0,
                        client: HermesAPIClient = HermesAPIClient(),
                        now: @escaping () -> Date = { Date() },
                        configurations provided: (() -> [HermesConfiguration])? = nil) async {
        if let inFlight {
            await inFlight.value
            return
        }
        if let lastSuccess, now().timeIntervalSince(lastSuccess) < minimumInterval { return }
        let configurations = provided?() ?? profiles().compactMap { try? AppSettings.configuration(profile: $0) }
        guard !configurations.isEmpty else { return }
        let task = Task {
            var reached = false
            // Un bot a la fois : l'echec de l'un (cle refusee) n'empeche pas les autres.
            for configuration in configurations {
                do {
                    var sessions = try await client.listSessions(configuration: configuration)
                    // Bot : sa conversation principale, masquee de la liste ordinaire.
                    if configuration.profile != nil,
                       let botChat = try? await client.botChatSession(configuration: configuration),
                       !sessions.contains(where: { $0.id == botChat.id }) {
                        sessions.append(botChat)
                    }
                    store.mergeRemoteSessions(sessions, profile: configuration.profile)
                    reached = true
                } catch {
                    // Mac injoignable ou bot refuse : sa liste locale reste affichee.
                }
            }
            if reached { lastSuccess = now() }
        }
        inFlight = task
        await task.value
        inFlight = nil
    }
}
