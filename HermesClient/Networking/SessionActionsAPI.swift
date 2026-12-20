import Foundation

/// Verrou de modele accepte par le Mac pour une session.
struct SessionModelLock: Equatable {
    var provider: String
    var model: String
}

/// Gestion des conversations du Mac : renommer, supprimer, dupliquer, verrouiller le modele.
/// Formes JSON lues dans `api_server.py` (`_handle_patch_session`, `_handle_delete_session`,
/// `_handle_fork_session`, `_handle_session_model_lock`).
extension HermesAPIClient {
    private func sessionURL(_ id: String, suffix: String = "", configuration: HermesConfiguration) throws -> URL {
        // `/` dans l'identifiant sortirait du chemin de la session.
        guard !id.isEmpty, !id.contains("/") else { throw HermesError.invalidResponse }
        return configuration.apiRoot.appendingPathComponent("api/sessions/\(id)\(suffix)")
    }

    private func send(_ method: String, url: URL, body: [String: Any]?,
                      configuration: HermesConfiguration) async throws -> Data {
        var request = makeRequest(configuration: configuration, url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return data
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw HermesError.invalidResponse
        }
        return json
    }

    /// `PATCH /api/sessions/{id}` : renomme la session. Renvoie le titre enregistre par le Mac, si indique.
    @discardableResult
    func renameSession(id: String, title: String, configuration: HermesConfiguration) async throws -> String? {
        let data = try await send("PATCH", url: try sessionURL(id, configuration: configuration),
                                  body: ["title": title], configuration: configuration)
        let session = try jsonObject(data)["session"] as? [String: Any]
        return (session?["title"] as? String)?.nilIfEmpty
    }

    /// `DELETE /api/sessions/{id}` : supprime la session sur le Mac. `false` si le Mac ne l'a pas supprimee.
    func deleteSession(id: String, configuration: HermesConfiguration) async throws -> Bool {
        let data = try await send("DELETE", url: try sessionURL(id, configuration: configuration),
                                  body: nil, configuration: configuration)
        return try jsonObject(data)["deleted"] as? Bool ?? false
    }

    /// `POST /api/sessions/{id}/fork` : copie la conversation dans une nouvelle session.
    func forkSession(id: String, configuration: HermesConfiguration) async throws -> RemoteSession {
        let data = try await send("POST", url: try sessionURL(id, suffix: "/fork", configuration: configuration),
                                  body: [:], configuration: configuration)
        guard let session = try jsonObject(data)["session"] as? [String: Any] else { throw HermesError.invalidResponse }
        let wrapped = try JSONSerialization.data(withJSONObject: ["data": [session]])
        guard let fork = try RemoteSessionDecoder.sessions(from: wrapped, includeHidden: true).first else {
            throw HermesError.invalidResponse
        }
        return fork
    }

    /// `POST /api/sessions/{id}/model` : verrouille le modele de la session (`require_model_lock`).
    func lockSessionModel(id: String, provider: String, model: String,
                          configuration: HermesConfiguration) async throws -> SessionModelLock {
        let data = try await send("POST", url: try sessionURL(id, suffix: "/model", configuration: configuration),
                                  body: ["provider": provider, "model": model, "require_model_lock": true],
                                  configuration: configuration)
        let runtime = try jsonObject(data)["runtime"] as? [String: Any]
        return SessionModelLock(
            provider: (runtime?["provider"] as? String)?.nilIfEmpty ?? provider,
            model: (runtime?["model"] as? String)?.nilIfEmpty ?? model)
    }
}
