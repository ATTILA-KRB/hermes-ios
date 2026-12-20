import Foundation
import Observation

/// Etat des ecrans « capacites » : skills, outils, modeles, etat du Mac. Lecture seule, API principale.
@MainActor @Observable
final class CapabilitiesViewModel {
    enum Phase: Equatable { case idle, loading, loaded, failed(String) }

    let profile: String?
    private(set) var skills: [CapabilitySkill] = []
    private(set) var toolsets: [CapabilityToolset] = []
    private(set) var modelOptions: ModelOptions?
    private(set) var health: MacHealth?
    private(set) var capabilities: ServerCapabilities?
    private(set) var skillsPhase: Phase = .idle
    private(set) var toolsetsPhase: Phase = .idle
    private(set) var modelsPhase: Phase = .idle
    private(set) var healthPhase: Phase = .idle

    private let client: HermesAPIClient
    private let configuration: (String?) throws -> HermesConfiguration
    private let cache: ServerCapabilitiesCache

    init(profile: String?, client: HermesAPIClient = HermesAPIClient(),
         configuration: @escaping (String?) throws -> HermesConfiguration = { try AppSettings.configuration(profile: $0) },
         cache: ServerCapabilitiesCache = ServerCapabilitiesCache()) {
        self.profile = profile
        self.client = client
        self.configuration = configuration
        self.cache = cache
        capabilities = cache.load(profile: profile)
    }

    /// Execute `work` en suivant la phase ; en cas d'echec la liste deja chargee reste affichee.
    private func run(_ phase: ReferenceWritableKeyPath<CapabilitiesViewModel, Phase>,
                     _ work: (HermesConfiguration) async throws -> Void) async {
        self[keyPath: phase] = .loading
        do {
            try await work(try configuration(profile))
            self[keyPath: phase] = .loaded
        } catch {
            self[keyPath: phase] = .failed(HermesError.describe(error))
        }
    }

    func loadSkills() async {
        await run(\.skillsPhase) { skills = try await client.skills(configuration: $0) }
    }

    func loadToolsets() async {
        await run(\.toolsetsPhase) { toolsets = try await client.toolsets(configuration: $0) }
    }

    func loadModelOptions() async {
        await run(\.modelsPhase) { modelOptions = try await client.modelOptions(configuration: $0) }
    }

    /// Sante detaillee + fonctions du serveur (le cache sert si `/v1/capabilities` est absent).
    func loadHealth() async {
        await run(\.healthPhase) {
            health = try await client.detailedHealth(configuration: $0)
            capabilities = try await cache.refresh(client: client, configuration: $0) ?? capabilities
        }
    }
}
