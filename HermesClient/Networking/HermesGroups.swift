import Foundation

/// Groupes de discussion du Mac (`/api/groups`, patch local du gateway).
extension HermesAPIClient {
    /// Groupes heberges par ce bot. Une 404 (gateway sans le patch) donne une liste vide.
    func listGroups(configuration: HermesConfiguration) async throws -> [GroupRoom] {
        var components = URLComponents(
            url: configuration.apiRoot.appendingPathComponent("api/groups"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "100")]
        guard let url = components?.url else { throw HermesError.invalidBaseURL }
        var request = makeRequest(configuration: configuration, url: url)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return [] }
        try Self.validate(response, body: data)
        return try GroupDecoder.rooms(from: data, host: configuration.profile)
    }

    func groupActivity(room: GroupRoom, configuration: HermesConfiguration) async throws -> GroupActivity {
        var request = makeRequest(configuration: configuration, path: "api/groups/\(room.roomID)")
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return try GroupDecoder.activity(from: data, members: room.members)
    }

    /// Evenements apres `sinceSeq` (une page de 500 au plus).
    func groupLog(roomID: String, sinceSeq: Int, configuration: HermesConfiguration) async throws -> GroupLogPage {
        var components = URLComponents(
            url: configuration.apiRoot.appendingPathComponent("api/groups/\(roomID)/log"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "since_seq", value: String(sinceSeq)),
                                  URLQueryItem(name: "limit", value: "500")]
        guard let url = components?.url else { throw HermesError.invalidBaseURL }
        var request = makeRequest(configuration: configuration, url: url)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return try GroupDecoder.log(from: data)
    }

    /// Envoie un message au groupe. `clientEventID` reste le meme d'un renvoi a l'autre :
    /// le Mac n'enregistre le message qu'une fois.
    func sendGroupMessage(roomID: String, text: String, clientEventID: String,
                          configuration: HermesConfiguration) async throws {
        try await post("api/groups/\(roomID)/messages",
                       body: ["text": text, "client_event_id": clientEventID], configuration: configuration)
    }

    func stopGroup(roomID: String, configuration: HermesConfiguration) async throws {
        try await post("api/groups/\(roomID)/stop", body: [:], configuration: configuration)
    }

    func continueGroup(roomID: String, discussionEventID: String, configuration: HermesConfiguration) async throws {
        try await post("api/groups/\(roomID)/continue",
                       body: ["discussion_event_id": discussionEventID], configuration: configuration)
    }

    private func post(_ path: String, body: [String: String], configuration: HermesConfiguration) async throws {
        var request = makeRequest(configuration: configuration, path: path)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
    }
}

// MARK: - Creation (POST /api/groups)

/// Regles de saisie d'un groupe : memes regles a la saisie et a l'envoi.
enum GroupInputRules {
    static let maxNameLength = 200
    static let memberRange = 2...6
    /// Reglage (UserDefaults) : profils prives, separes par des virgules. Vide par defaut.
    static let privateProfilesKey = "hermes.privateProfiles"
    /// Profil toujours exclu des choix, en plus des profils prives.
    static let alwaysExcludedProfile = "default"

    /// Profils prives configures (texte « a, b » decoupe, sans vides).
    static func privateProfiles(defaults: UserDefaults = .standard) -> [String] {
        parsePrivateProfiles(defaults.string(forKey: privateProfilesKey) ?? "")
    }

    static func parsePrivateProfiles(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Retire les caracteres de controle (Cc, retours a la ligne compris) et de format (Cf), borne a 200.
    static func clean(_ text: String) -> String {
        let kept = String.UnicodeScalarView(text.unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
        })
        return String(String(kept).prefix(maxNameLength))
    }

    static func isValid(name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= maxNameLength && clean(trimmed) == trimmed
    }

    /// `default` et les profils prives sont exclus ; comparaison sans casse, diacritiques ni espaces autour.
    static func isExcluded(_ profile: String, among privateProfiles: [String] = privateProfiles()) -> Bool {
        let name = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([alwaysExcludedProfile] + privateProfiles).contains {
            name.compare($0.trimmingCharacters(in: .whitespacesAndNewlines),
                         options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    /// Participants choisissables : tous les Bots sauf `default` et les profils prives.
    static func selectable(_ bots: [Bot], among privateProfiles: [String] = privateProfiles()) -> [Bot] {
        bots.filter { !isExcluded($0.profile, among: privateProfiles) }
    }

    static func isValid(clientRequestID id: String) -> Bool {
        id.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    }

    /// Profils tries, sans doublon (casse ignoree).
    static func normalized(members: [String]) -> [String] {
        var seen = Set<String>()
        return members.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .sorted()
    }
}

/// Echec de creation : messages fixes, sans echo de la saisie ni du corps de la reponse.
enum GroupCreateError: LocalizedError, Equatable {
    case badRequest, forbidden, conflict, rateLimited, network, unauthorized, invalidResponse, failed
    /// 503 `error.code == not_ready` bien forme : le gateway n'etait pas pret, rien n'a ete ecrit.
    case notReady
    /// Connexion refusee : la requete n'a pas atteint le serveur.
    case refused

    /// `true` : l'issue est incertaine, la salle a peut-etre ete creee (timeout, 502/504, 5xx, reponse invalide...).
    var isUncertain: Bool {
        switch self {
        case .network, .invalidResponse, .failed: true
        case .badRequest, .forbidden, .conflict, .rateLimited, .unauthorized, .notReady, .refused: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .badRequest: "Création impossible : vérifiez le nom et les participants."
        case .forbidden: "Ce groupe ne peut pas inclure ces participants."
        case .conflict: "Cette création est déjà en cours avec d'autres paramètres. Réessayez."
        case .rateLimited: "Trop de groupes ou trop de demandes. Réessayez plus tard."
        case .network, .notReady, .refused: "Connexion impossible. Réessayez."
        case .unauthorized: "Clé API refusée par le serveur. Vérifie la clé dans les réglages."
        case .invalidResponse: "Réponse inattendue du serveur."
        case .failed: "Création impossible. Réessayez plus tard."
        }
    }
}

struct GroupCreateResult: Equatable {
    var room: GroupRoom
    /// `true` : la salle existait deja (retry identique, HTTP 200).
    var idempotent: Bool
}

extension HermesAPIClient {
    /// Cree un groupe. Le corps ne porte jamais de `room_id` ; `clientRequestID` reste le meme pour un
    /// retry a l'identique (le serveur repond 200 `idempotent`). Authentifie par la cle API (:8642).
    func createGroup(name: String, members: [String], clientRequestID: String,
                     configuration: HermesConfiguration) async throws -> GroupCreateResult {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profiles = GroupInputRules.normalized(members: members)
        guard GroupInputRules.isValid(name: name), GroupInputRules.memberRange.contains(profiles.count),
              GroupInputRules.isValid(clientRequestID: clientRequestID)
        else { throw GroupCreateError.badRequest }

        let body: [String: Any] = [
            "client_request_id": clientRequestID,
            "name": name,
            "members": profiles.map { ["profile": $0, "handle": $0] },
        ]
        var request = makeRequest(configuration: configuration, path: "api/groups")
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw GroupCreateError.refused
        } catch {
            throw GroupCreateError.network
        }
        guard let http = response as? HTTPURLResponse else { throw GroupCreateError.invalidResponse }
        switch http.statusCode {
        case 200, 201: return try GroupDecoder.created(from: data, host: configuration.profile)
        case 400: throw GroupCreateError.badRequest
        case 401: throw GroupCreateError.unauthorized
        case 403: throw GroupCreateError.forbidden
        case 409: throw GroupCreateError.conflict
        case 429: throw GroupCreateError.rateLimited
        // 503 {"error":{"code":"not_ready"}} bien forme : certainement rien d'ecrit. Les autres 502/503/504
        // sont incertains. Meme cle au retry dans tous les cas.
        case 503 where Self.isNotReady(data): throw GroupCreateError.notReady
        case 502, 503, 504: throw GroupCreateError.network
        default: throw GroupCreateError.failed
        }
    }
}

extension HermesAPIClient {
    static func isNotReady(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return false }
        return error["code"] as? String == "not_ready"
    }
}

extension GroupDecoder {
    /// Reponse de `POST /api/groups` : champs inconnus ignores, `created_at` et `idempotent`
    /// facultatifs ; `room_id` absent ou vide = echec.
    static func created(from data: Data, host: String?) throws -> GroupCreateResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roomID = (json["room_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !roomID.isEmpty
        else { throw GroupCreateError.invalidResponse }
        let members = (json["members"] as? [[String: Any]] ?? []).compactMap { row -> GroupMember? in
            guard let profile = (row["profile"] as? String)?.nilIfEmpty else { return nil }
            return GroupMember(memberID: (row["member_id"] as? String)?.nilIfEmpty ?? profile, profile: profile,
                               displayName: (row["display_name"] as? String)?.nilIfEmpty)
        }
        let created = date(json["created_at"])
        let room = GroupRoom(roomID: roomID, name: (json["name"] as? String)?.nilIfEmpty ?? roomID,
                             members: members, updatedAt: created ?? Date(), latestSeq: 0, host: host,
                             createdAt: created)
        return GroupCreateResult(room: room, idempotent: json["idempotent"] as? Bool ?? false)
    }
}
