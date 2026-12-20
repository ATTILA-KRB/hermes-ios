import Foundation
import Observation

/// Etat des ecrans de gestion : charge profils, skills et kanban en lecture seule via le proxy :8443.
@MainActor @Observable
final class ManagementViewModel {
    enum Phase: Equatable { case idle, loading, loaded, unavailable, unauthorized, failed(String) }

    private(set) var phase: Phase = .idle
    private(set) var profiles: [MgmtProfile] = []
    private(set) var skills: [MgmtSkill] = []
    private(set) var cards: [KanbanCard] = []
    private(set) var sidebar: MgmtSidebar?
    private(set) var activeProfile: String?

    private let client: HermesManagementClient
    private let configuration: () -> ManagementConfiguration?
    private let onUnauthorized: () -> Void

    init(client: HermesManagementClient = HermesManagementClient(),
         configuration: @escaping () -> ManagementConfiguration? = { AppSettings.managementConfiguration() },
         onUnauthorized: @escaping () -> Void = { AppSettings.clearMgmtToken() }) {
        self.client = client
        self.configuration = configuration
        self.onUnauthorized = onUnauthorized
    }

    /// Cartes groupees par statut, dans l'ordre du flux kanban puis l'ordre d'apparition.
    var cardSections: [(status: String, cards: [KanbanCard])] {
        let order = ["triage", "todo", "ready", "running", "blocked", "review", "done"]
        let grouped = Dictionary(grouping: cards, by: \.status)
        return grouped.keys
            .sorted { (order.firstIndex(of: $0) ?? order.count, $0) < (order.firstIndex(of: $1) ?? order.count, $1) }
            .map { ($0, grouped[$0] ?? []) }
    }

    /// Sessions recentes d'un Bot (lecture de `sidebar`).
    func recentSessions(of profile: String) -> [MgmtSession] {
        (sidebar?.sessions ?? []).filter { $0.profile == profile }
    }

    /// Fiche d'une tache (commentaires compris) ; nil si le proxy ne l'expose pas (404/403).
    func detail(of card: KanbanCard) async -> Result<KanbanTaskDetail?, Error> {
        guard let configuration = configuration() else { return .success(nil) }
        do { return .success(try await client.kanbanTask(id: card.id, configuration)) }
        catch ManagementError.unavailable { return .success(nil) }
        catch ManagementError.unauthorized { onUnauthorized(); phase = .unauthorized; return .failure(ManagementError.unauthorized) }
        catch { return .failure(error) }
    }

    func load() async {
        guard let configuration = configuration() else { phase = .unavailable; return }
        phase = .loading
        guard await client.isAvailable(configuration) else { phase = .unavailable; return }
        do {
            // Chaque liste est independante : une route absente n'empeche pas les autres.
            profiles = try await value(try await client.profiles(configuration), or: profiles)
            skills = try await value(try await client.skills(configuration), or: skills)
            cards = try await value(try await client.kanban(configuration), or: cards)
            // Complements de la fiche Bot : une forme inattendue ne doit pas faire echouer le reste.
            sidebar = try await optional(try await client.sidebar(limit: 20, configuration), or: sidebar)
            activeProfile = try await optional(try await client.activeProfile(configuration), or: activeProfile)
            phase = .loaded
        } catch ManagementError.unauthorized {
            onUnauthorized()
            profiles = []; skills = []; cards = []; sidebar = nil; activeProfile = nil
            phase = .unauthorized
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// 404/403 = route absente de la liste blanche : on garde la valeur precedente sans erreur.
    private func value<T>(_ work: @autoclosure () async throws -> T, or fallback: T) async throws -> T {
        do { return try await work() } catch ManagementError.unavailable { return fallback }
    }

    /// Comme `value`, et toute reponse illisible garde aussi la valeur precedente.
    private func optional<T>(_ work: @autoclosure () async throws -> T, or fallback: T) async throws -> T {
        do { return try await work() }
        catch ManagementError.unavailable { return fallback }
        catch ManagementError.invalidResponse { return fallback }
    }
}
