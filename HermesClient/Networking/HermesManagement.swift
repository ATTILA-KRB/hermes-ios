import Foundation
import Security

/// Acces « gestion » du Mac (profils, skills, kanban) via le proxy `hermes-mobile-gw`, publie par
/// `tailscale serve --https=8443` (ADR-0001 rev. 2) : lecture seule en v1, jeton `hmc_…` dedie a l'app.
/// Le jeton `hmc_` n'est jamais envoye au gateway (:8642), ni la cle API a ce proxy.
struct ManagementConfiguration: Equatable {
    /// Meme machine que le gateway, port 8443 (pas de prefixe de chemin).
    var root: URL
    var token: String

    static let port = 8443

    /// Derive la racine du proxy de l'adresse du gateway : meme hote, port 8443, HTTPS (ou `hermes-iroh://<id>:8443`).
    static func root(from gatewayURL: URL) -> URL? {
        guard let host = gatewayURL.host else { return nil }
        var components = URLComponents()
        // Adresse iroh : meme schema, le port 8443 choisit l'ALPN de gestion (`hermes-mgmt/1`).
        components.scheme = gatewayURL.scheme?.lowercased() == IrohAddress.scheme ? IrohAddress.scheme : "https"
        components.host = host
        components.port = port
        return components.url
    }

    init(root: URL, token: String) {
        self.root = root
        self.token = token
    }

    init?(gatewayURL: URL, token: String) {
        guard let root = Self.root(from: gatewayURL) else { return nil }
        self.init(root: root, token: token)
    }
}

/// 404/403 (liste blanche) : fonction masquee, pas une panne. 401 : jeton revoque, a effacer (`AppSettings.clearMgmtToken`).
enum ManagementError: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case unavailable
    case http(Int)
    case invalidResponse
    /// 429 : le proxy limite le debit ; `Retry-After` en secondes quand il le donne.
    case rateLimited(retryAfter: TimeInterval?)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Accès gestion non configuré (jeton manquant)."
        case .unauthorized: "Jeton de gestion refusé ou révoqué."
        case .unavailable: "Fonction indisponible sur ce serveur."
        case let .http(status): "Erreur HTTP \(status)."
        case .invalidResponse: "Réponse inattendue du serveur."
        case let .rateLimited(retryAfter):
            retryAfter.map { "Trop de requêtes : réessaie dans \(Int($0.rounded(.up))) s." } ?? "Trop de requêtes : réessaie dans un instant."
        }
    }
}

/// Un Bot (profil Hermes) : element de `GET /api/profiles` (le detail n'a pas de route propre).
struct MgmtProfile: Identifiable, Equatable, Hashable {
    var name: String
    var displayName: String
    var model: String?
    var provider: String?
    var summary: String?
    var isDefault = false
    var gatewayRunning: Bool?
    var skillCount: Int?
    var id: String { name }
}

/// Session recente d'un profil (`GET /api/profiles/sessions/sidebar`).
struct MgmtSession: Identifiable, Equatable, Hashable {
    var id: String
    var profile: String
    var title: String?
    var messageCount: Int
    var lastActivity: Date?
}

struct MgmtSidebar: Equatable {
    var sessions: [MgmtSession]
    /// Cout estime par profil, en USD.
    var costByProfile: [String: Double]
}

/// Fonctions annoncees par `GET /api/health`. Une valeur nil = non annoncee : on essaie, et un 404 masque la fonction.
struct ManagementCapabilities: Equatable {
    var version: String?

    static func decode(_ data: Data) -> ManagementCapabilities {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ManagementCapabilities()
        }
        return ManagementCapabilities(version: (json["displayVersion"] ?? json["version"]) as? String)
    }
}

struct MgmtSkill: Identifiable, Equatable, Hashable {
    var name: String
    var summary: String
    var id: String { name }
}

struct KanbanCard: Identifiable, Equatable, Hashable {
    var id: String
    var title: String
    var status: String
    var assignee: String?
    var priority: Int = 0
}

struct KanbanComment: Identifiable, Equatable, Hashable {
    var id: Int
    var author: String
    var body: String
    var createdAt: Date?
}

/// Fiche d'une tache (`GET /tasks/{id}`), lecture seule : commentaires, liens, dernier resume.
struct KanbanTaskDetail: Equatable {
    var card: KanbanCard
    var body: String?
    var summary: String?
    var parents: [String]
    var children: [String]
    var comments: [KanbanComment]
}

/// Decodage tolerant : champs inconnus ignores, formes `[...]` ou `{"cle":[...]}` acceptees.
enum ManagementDecoder {
    private static func items(_ data: Data, keys: [String]) throws -> [[String: Any]] {
        let json = try JSONSerialization.jsonObject(with: data)
        if let array = json as? [[String: Any]] { return array }
        if let object = json as? [String: Any] {
            for key in keys {
                if let array = object[key] as? [[String: Any]] { return array }
                if let named = object[key] as? [String: Any] {
                    return named.compactMap { name, value in
                        guard var item = value as? [String: Any] else { return nil }
                        item["name"] = item["name"] ?? name
                        return item
                    }.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
                }
            }
        }
        throw ManagementError.invalidResponse
    }

    static func profiles(from data: Data) throws -> [MgmtProfile] {
        try items(data, keys: ["profiles", "data"]).compactMap { item in
            guard let name = (item["name"] ?? item["profile"] ?? item["id"]) as? String,
                  Bot.normalizedProfile(name) != nil || name == "default" else { return nil }
            let display = (item["display_name"] ?? item["bot_title"] ?? item["title"]) as? String
            let description = (item["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return MgmtProfile(
                name: name, displayName: display?.isEmpty == false ? display! : name,
                model: (item["model"] as? String)?.nilIfEmpty, provider: (item["provider"] as? String)?.nilIfEmpty,
                summary: description?.isEmpty == false ? description : nil,
                isDefault: (item["is_default"] as? Bool) ?? (name == "default"),
                gatewayRunning: item["gateway_running"] as? Bool, skillCount: item["skill_count"] as? Int)
        }
    }

    /// `GET /api/profiles/active` : `{"active":…,"current":…}` ; le profil actif du Mac.
    static func activeProfile(from data: Data) throws -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = (object["active"] ?? object["current"] ?? object["name"]) as? String, !name.isEmpty
        else { throw ManagementError.invalidResponse }
        return name
    }

    /// `GET /api/profiles/sessions/sidebar` : `{"recents":{"sessions":[…],"profiles_usage":{p:{cost_usd}}}}`.
    static func sidebar(from data: Data) throws -> MgmtSidebar {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ManagementError.invalidResponse
        }
        let recents = (root["recents"] as? [String: Any]) ?? root
        guard let rows = recents["sessions"] as? [[String: Any]] else { throw ManagementError.invalidResponse }
        let sessions = rows.compactMap { row -> MgmtSession? in
            guard let id = row["id"] as? String else { return nil }
            let profile = (row["profile_name"] as? String) ?? "default"
            let seconds = (row["last_activity_at"] as? Double) ?? (row["started_at"] as? Double)
            return MgmtSession(id: id, profile: profile, title: (row["title"] as? String)?.nilIfEmpty,
                               messageCount: (row["message_count"] as? Int) ?? 0,
                               lastActivity: seconds.map(Date.init(timeIntervalSince1970:)))
        }
        var costs: [String: Double] = [:]
        for (name, value) in (recents["profiles_usage"] as? [String: Any]) ?? [:] {
            if let cost = (value as? [String: Any])?["cost_usd"] as? Double { costs[name] = cost }
        }
        return MgmtSidebar(sessions: sessions, costByProfile: costs)
    }

    static func skills(from data: Data) throws -> [MgmtSkill] {
        try items(data, keys: ["skills", "data"]).compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            return MgmtSkill(name: name, summary: (item["description"] as? String) ?? "")
        }
    }

    /// Cartes d'un board : `tasks` a plat ou `columns[].tasks[]` (le statut vient alors de la colonne).
    static func cards(from data: Data) throws -> [KanbanCard] {
        let json = try JSONSerialization.jsonObject(with: data)
        guard let object = json as? [String: Any] else { throw ManagementError.invalidResponse }
        func card(_ item: [String: Any], column: String?) -> KanbanCard? {
            guard let id = item["id"] as? String else { return nil }
            return KanbanCard(id: id, title: (item["title"] as? String) ?? id,
                              status: (item["status"] as? String) ?? column ?? "",
                              assignee: item["assignee"] as? String,
                              priority: item["priority"] as? Int ?? 0)
        }
        if let columns = object["columns"] as? [[String: Any]] {
            return columns.flatMap { column -> [KanbanCard] in
                let name = (column["name"] ?? column["status"]) as? String
                return ((column["tasks"] as? [[String: Any]]) ?? []).compactMap { card($0, column: name) }
            }
        }
        if let tasks = object["tasks"] as? [[String: Any]] { return tasks.compactMap { card($0, column: nil) } }
        throw ManagementError.invalidResponse
    }
}

extension ManagementDecoder {
    /// `{task, comments, links:{parents,children}}` ; champs absents tolerés.
    static func taskDetail(from data: Data) throws -> KanbanTaskDetail {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let task = object["task"] as? [String: Any], let id = task["id"] as? String
        else { throw ManagementError.invalidResponse }
        func text(_ key: String) -> String? { (task[key] as? String)?.nilIfEmpty }
        let links = object["links"] as? [String: Any]
        let comments = ((object["comments"] as? [[String: Any]]) ?? []).compactMap { item -> KanbanComment? in
            guard let body = item["body"] as? String else { return nil }
            let seconds = (item["created_at"] as? Double) ?? (item["created_at"] as? Int).map(Double.init)
            return KanbanComment(id: item["id"] as? Int ?? 0, author: (item["author"] as? String) ?? "",
                                 body: body, createdAt: seconds.map { Date(timeIntervalSince1970: $0) })
        }.sorted { ($0.createdAt ?? .distantPast, $0.id) < ($1.createdAt ?? .distantPast, $1.id) }
        return KanbanTaskDetail(
            card: KanbanCard(id: id, title: text("title") ?? id, status: text("status") ?? "",
                             assignee: text("assignee"), priority: task["priority"] as? Int ?? 0),
            body: text("body"), summary: text("latest_summary") ?? text("result"),
            parents: (links?["parents"] as? [String]) ?? [], children: (links?["children"] as? [String]) ?? [],
            comments: comments)
    }

    /// Identifiant de tache : `t_` + 8 hexa, seule forme admise par le proxy (ADR-0001).
    static func isTaskID(_ id: String) -> Bool {
        id.range(of: #"^t_[0-9a-f]{8}$"#, options: .regularExpression) != nil
    }
}

struct HermesManagementClient {
    let session: URLSession
    init(session: URLSession = HermesAPIClient.makeSession()) { self.session = session }

    func profiles(_ configuration: ManagementConfiguration) async throws -> [MgmtProfile] {
        try ManagementDecoder.profiles(from: await get("api/profiles", configuration))
    }

    func skills(_ configuration: ManagementConfiguration) async throws -> [MgmtSkill] {
        try ManagementDecoder.skills(from: await get("api/skills", configuration))
    }

    /// Detail d'un Bot : pas de `GET /api/profiles/{name}` cote Hermes, c'est un element de la liste.
    func profile(named name: String, _ configuration: ManagementConfiguration) async throws -> MgmtProfile? {
        try await profiles(configuration).first { $0.name == name }
    }

    func activeProfile(_ configuration: ManagementConfiguration) async throws -> String {
        try ManagementDecoder.activeProfile(from: await get("api/profiles/active", configuration))
    }

    func sidebar(recentsProfile: String? = nil, limit: Int? = nil,
                 _ configuration: ManagementConfiguration) async throws -> MgmtSidebar {
        var query: [URLQueryItem] = []
        if let recentsProfile { query.append(URLQueryItem(name: "recents_profile", value: recentsProfile)) }
        if let limit { query.append(URLQueryItem(name: "recents_limit", value: String(limit))) }
        return try ManagementDecoder.sidebar(from: await get("api/profiles/sessions/sidebar", configuration, query: query))
    }

    /// Fonctions annoncees par le proxy ; 404/403 = proxy absent ou sans `/api/health` : aucune fonction.
    func capabilities(_ configuration: ManagementConfiguration) async -> ManagementCapabilities? {
        guard let data = try? await get("api/health", configuration) else { return nil }
        return ManagementCapabilities.decode(data)
    }

    /// Capacite « gestion » : `GET /api/health` repond. Faux (404/403/reseau) = ecrans de gestion masques.
    func isAvailable(_ configuration: ManagementConfiguration) async -> Bool {
        (try? await get("api/health", configuration)) != nil
    }

    func kanban(board: String? = nil, _ configuration: ManagementConfiguration) async throws -> [KanbanCard] {
        try ManagementDecoder.cards(from: await get("api/plugins/kanban/board", configuration,
                                                    query: board.map { [URLQueryItem(name: "board", value: $0)] } ?? []))
    }

    func kanbanTask(id: String, board: String? = nil, _ configuration: ManagementConfiguration) async throws -> KanbanTaskDetail {
        guard ManagementDecoder.isTaskID(id) else { throw ManagementError.invalidResponse }
        return try ManagementDecoder.taskDetail(from: await get("api/plugins/kanban/tasks/\(id)", configuration,
            query: board.map { [URLQueryItem(name: "board", value: $0)] } ?? []))
    }

    /// Lecture seule (ADR-0001 rév. 3) : le client de gestion n'émet que des GET.
    private func get(_ path: String, _ configuration: ManagementConfiguration,
                     query: [URLQueryItem] = []) async throws -> Data {
        guard !configuration.token.isEmpty else { throw ManagementError.notConfigured }
        var components = URLComponents(url: configuration.root.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw ManagementError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(configuration.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        switch http?.statusCode ?? 0 {
        case 200..<300: return data
        case 401: throw ManagementError.unauthorized
        case 403, 404: throw ManagementError.unavailable
        case 429: throw ManagementError.rateLimited(retryAfter: http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        case let status: throw ManagementError.http(status)
        }
    }
}

extension AppSettings {
    static let mgmtTokenAccount = "hermes.mgmtToken"

    /// Nettoie le champ (espaces/retours) puis valide le format AVANT toute ecriture : un jeton invalide
    /// leve `ManagementTokenError.invalidFormat`, le Trousseau et l'ancien jeton restent intacts.
    /// Vide : efface le jeton. Valeur inchangee : aucune ecriture.
    static func saveMgmtToken(_ value: String) throws {
        let cleaned = ManagementTokenFormat.sanitized(value)
        if cleaned.isEmpty { KeychainStore.delete(account: mgmtTokenAccount); return }
        guard ManagementTokenFormat.isValid(cleaned) else { throw ManagementTokenError.invalidFormat }
        try KeychainStore.save(cleaned, account: mgmtTokenAccount, accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
    }

    static func clearMgmtToken() { KeychainStore.delete(account: mgmtTokenAccount) }

    /// Nil tant que l'URL ou le jeton de gestion ne sont pas renseignes.
    static func managementConfiguration(defaults: UserDefaults = .standard,
                                        allowLocal: Bool = ServerAddressValidator.allowsLocalByDefault) -> ManagementConfiguration? {
        // Adresse enregistree refusee par le validateur : le jeton n'est jamais envoye.
        guard let url = try? validatedBaseURL(defaults: defaults, allowLocal: allowLocal),
              let token = KeychainStore.read(account: mgmtTokenAccount), !token.isEmpty
        else { return nil }
        return ManagementConfiguration(gatewayURL: url, token: token)
    }
}
