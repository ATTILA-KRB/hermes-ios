import Foundation

// MARK: - Modeles (API principale, lecture seule)

/// Skill installee sur le Mac (`GET /v1/skills`).
struct CapabilitySkill: Hashable, Identifiable {
    var name: String
    var description: String
    var category: String?
    var id: String { name }

    /// Categorie des skills sans categorie : toujours en dernier.
    static let otherCategory = "autres"

    /// Skills filtrees (sans casse ni accents, nom + description + categorie) puis groupees par categorie.
    static func grouped(_ skills: [CapabilitySkill], query: String) -> [(category: String, skills: [CapabilitySkill])] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let kept = needle.isEmpty ? skills : skills.filter { skill in
            [skill.name, skill.description, skill.category ?? ""].contains { $0.range(of: needle, options: options) != nil }
        }
        let groups = Dictionary(grouping: kept) { $0.category ?? otherCategory }
        return groups.keys
            .sorted { lhs, rhs in
                if lhs == otherCategory || rhs == otherCategory { return rhs == otherCategory && lhs != otherCategory }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            }
            .map { ($0, (groups[$0] ?? []).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) }
    }
}

/// Ensemble d'outils (`GET /v1/toolsets`).
struct CapabilityToolset: Equatable, Identifiable {
    var name: String
    var label: String?
    var description: String
    var enabled: Bool
    var configured: Bool
    var tools: [String]
    var id: String { name }

    /// Libelle du serveur (souvent precede d'un pictogramme), sinon le nom technique.
    var displayName: String {
        let trimmed = (label ?? "").drop {
            $0.isWhitespace || $0.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }
        }
        let text = String(trimmed).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? name : text
    }
}

/// Fonctions du serveur (`GET /v1/capabilities`). Une fonction absente vaut « non disponible » :
/// les autres ecrans s'en servent pour masquer ce que le serveur ne sait pas faire.
struct ServerCapabilities: Equatable, Codable {
    var platform: String
    var model: String
    var features: [String: Bool]

    func isEnabled(_ feature: String) -> Bool { features[feature] ?? false }

    var runSteer: Bool { isEnabled("run_steer") }
    var runApproval: Bool { isEnabled("run_approval_response") }
    var approvalEvents: Bool { isEnabled("approval_events") }
    var sessionResources: Bool { isEnabled("session_resources") }
    var runStop: Bool { isEnabled("run_stop") }
    var runsIdempotency: Bool { isEnabled("runs_idempotency") }
    var modelOptions: Bool { isEnabled("model_options") }
    var sessionFork: Bool { isEnabled("session_fork") }
    var sessionModelLock: Bool { isEnabled("session_model_lock") }
    var skillsAPI: Bool { isEnabled("skills_api") }
    var jobsAdmin: Bool { isEnabled("jobs_admin") }
    var reasoningStreaming: Bool { isEnabled("reasoning_streaming") }
}

/// Fournisseur de modeles (`GET /api/model/options`).
struct ModelProvider: Equatable, Identifiable {
    var slug: String
    var name: String
    var isCurrent: Bool
    var models: [String]
    var authenticated: Bool
    var warning: String?
    var id: String { slug }
}

struct ModelOptions: Equatable {
    var providers: [ModelProvider]
    var currentModel: String?
    var currentProvider: String?

    func isCurrent(provider: String, model: String) -> Bool {
        provider == currentProvider && model == currentModel
    }

    /// Fournisseur courant en tete, son modele courant en premier ; le reste garde l'ordre du serveur.
    /// Sans cela le modele utilise est enfoui sous les catalogues des autres fournisseurs.
    private var ordered: [ModelProvider] {
        let current = providers.filter { $0.slug == currentProvider }.map { provider in
            var provider = provider
            if let model = currentModel, let index = provider.models.firstIndex(of: model) {
                provider.models.insert(provider.models.remove(at: index), at: 0)
            }
            return provider
        }
        return current + providers.filter { $0.slug != currentProvider }
    }

    /// Fournisseurs a afficher : authentifies seulement par defaut, filtres par la recherche
    /// (nom du fournisseur : tous ses modeles ; sinon seuls les modeles qui correspondent).
    func visibleProviders(showAll: Bool, query: String) -> [ModelProvider] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return ordered.compactMap { provider in
            guard showAll || provider.authenticated else { return nil }
            guard !needle.isEmpty else { return provider }
            if provider.name.range(of: needle, options: options) != nil
                || provider.slug.range(of: needle, options: options) != nil { return provider }
            var filtered = provider
            filtered.models = provider.models.filter { $0.range(of: needle, options: options) != nil }
            return filtered.models.isEmpty ? nil : filtered
        }
    }
}

/// Sante detaillee du gateway (`GET /health/detailed`).
struct MacHealth: Equatable {
    struct Platform: Equatable, Identifiable {
        var name: String
        var state: String
        var errorMessage: String?
        var needsAttention: Bool
        var id: String { name }
    }
    struct Check: Equatable, Identifiable {
        var name: String
        var status: String
        var detail: String?
        var id: String { name }
    }

    var status: String
    var version: String?
    var gatewayState: String?
    var platforms: [Platform]
    var checks: [Check]

    var isHealthy: Bool { status == "ok" }
    /// Causes d'un etat degrade : controles de disponibilite non « ok ».
    var problems: [Check] { checks.filter { $0.status != "ok" }.sorted { $0.name < $1.name } }
}

// MARK: - Decodage tolerant

enum CapabilitiesDecoder {
    private static func object(_ data: Data) throws -> [String: Any] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw HermesError.invalidResponse }
        return json
    }

    private static func items(_ data: Data) throws -> [[String: Any]] {
        guard let items = try object(data)["data"] as? [[String: Any]] else { throw HermesError.invalidResponse }
        return items
    }

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    static func skills(from data: Data) throws -> [CapabilitySkill] {
        try items(data).compactMap { item in
            guard let name = text(item["name"]) else { return nil }
            return CapabilitySkill(name: name, description: item["description"] as? String ?? "", category: text(item["category"]))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func toolsets(from data: Data) throws -> [CapabilityToolset] {
        try items(data).compactMap { item in
            guard let name = text(item["name"]) else { return nil }
            return CapabilityToolset(
                name: name, label: text(item["label"]), description: item["description"] as? String ?? "",
                enabled: item["enabled"] as? Bool ?? false, configured: item["configured"] as? Bool ?? false,
                tools: (item["tools"] as? [Any])?.compactMap { $0 as? String } ?? [])
        }
    }

    static func capabilities(from data: Data) throws -> ServerCapabilities {
        let json = try object(data)
        var features: [String: Bool] = [:]
        for (key, value) in json["features"] as? [String: Any] ?? [:] {
            if let flag = value as? Bool { features[key] = flag }
            else if let nested = value as? [String: Any], let flag = nested["supported"] as? Bool { features[key] = flag }
        }
        return ServerCapabilities(platform: json["platform"] as? String ?? "", model: json["model"] as? String ?? "", features: features)
    }

    static func modelOptions(from data: Data) throws -> ModelOptions {
        let json = try object(data)
        guard let list = json["providers"] as? [[String: Any]] else { throw HermesError.invalidResponse }
        let providers = list.compactMap { item -> ModelProvider? in
            guard let slug = text(item["slug"]) else { return nil }
            return ModelProvider(
                slug: slug, name: text(item["name"]) ?? slug, isCurrent: item["is_current"] as? Bool ?? false,
                models: (item["models"] as? [Any])?.compactMap { $0 as? String } ?? [],
                authenticated: item["authenticated"] as? Bool ?? false, warning: text(item["warning"]))
        }
        return ModelOptions(providers: providers, currentModel: text(json["model"]), currentProvider: text(json["provider"]))
    }

    static func health(from data: Data) throws -> MacHealth {
        let json = try object(data)
        guard let status = text(json["status"]) else { throw HermesError.invalidResponse }
        let platforms = (json["platforms"] as? [String: Any] ?? [:]).compactMap { name, value -> MacHealth.Platform? in
            guard let item = value as? [String: Any] else { return nil }
            return MacHealth.Platform(
                name: name, state: text(item["state"]) ?? text(item["status"]) ?? "inconnu",
                errorMessage: text(item["error_message"]), needsAttention: item["needs_attention"] as? Bool ?? false)
        }
        .sorted { $0.name < $1.name }
        let rawChecks = (json["readiness"] as? [String: Any])?["checks"] as? [String: Any] ?? [:]
        let checks = rawChecks.compactMap { name, value -> MacHealth.Check? in
            guard let item = value as? [String: Any] else { return nil }
            return MacHealth.Check(name: name, status: text(item["status"]) ?? "inconnu", detail: text(item["detail"]))
        }
        .sorted { $0.name < $1.name }
        return MacHealth(status: status, version: text(json["version"]), gatewayState: text(json["gateway_state"]),
                         platforms: platforms, checks: checks)
    }
}

// MARK: - Reseau

extension HermesAPIClient {
    private func capabilitiesGET(_ path: String, query: [URLQueryItem] = [],
                                 configuration: HermesConfiguration) async throws -> Data {
        var url = configuration.apiRoot.appendingPathComponent(path)
        if !query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = query
            url = parts.url ?? url
        }
        var request = makeRequest(configuration: configuration, url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return data
    }

    func skills(configuration: HermesConfiguration) async throws -> [CapabilitySkill] {
        try CapabilitiesDecoder.skills(from: try await capabilitiesGET("v1/skills", configuration: configuration))
    }

    func toolsets(configuration: HermesConfiguration) async throws -> [CapabilityToolset] {
        try CapabilitiesDecoder.toolsets(from: try await capabilitiesGET("v1/toolsets", configuration: configuration))
    }

    func serverCapabilities(configuration: HermesConfiguration) async throws -> ServerCapabilities {
        try CapabilitiesDecoder.capabilities(from: try await capabilitiesGET("v1/capabilities", configuration: configuration))
    }

    func modelOptions(configuration: HermesConfiguration) async throws -> ModelOptions {
        try CapabilitiesDecoder.modelOptions(from: try await capabilitiesGET(
            "api/model/options", query: [URLQueryItem(name: "include_unconfigured", value: "false")],
            configuration: configuration))
    }

    func detailedHealth(configuration: HermesConfiguration) async throws -> MacHealth {
        try CapabilitiesDecoder.health(from: try await capabilitiesGET("health/detailed", configuration: configuration))
    }
}

// MARK: - Cache par profil

/// Dernieres fonctions connues du serveur, par profil. Aucune donnee sensible : des booleens seulement.
struct ServerCapabilitiesCache {
    var defaults: UserDefaults = .standard

    static func key(profile: String?) -> String { "serverCapabilities.\(profile ?? "main")" }

    func load(profile: String?) -> ServerCapabilities? {
        guard let data = defaults.data(forKey: Self.key(profile: profile)) else { return nil }
        return try? JSONDecoder().decode(ServerCapabilities.self, from: data)
    }

    func save(_ capabilities: ServerCapabilities, profile: String?) {
        guard let data = try? JSONEncoder().encode(capabilities) else { return }
        defaults.set(data, forKey: Self.key(profile: profile))
    }

    /// Interroge le serveur et met le cache a jour. Serveur sans l'endpoint (404/405/501) ou injoignable :
    /// renvoie le dernier cache (nil s'il n'y en a pas). Jeton refuse : l'erreur remonte.
    @discardableResult
    func refresh(client: HermesAPIClient, configuration: HermesConfiguration) async throws -> ServerCapabilities? {
        do {
            let fresh = try await client.serverCapabilities(configuration: configuration)
            save(fresh, profile: configuration.profile)
            return fresh
        } catch HermesError.unauthorized {
            throw HermesError.unauthorized
        } catch {
            return load(profile: configuration.profile)
        }
    }
}
