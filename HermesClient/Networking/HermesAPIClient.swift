import Foundation

struct HermesConfiguration: Equatable {
    var baseURL: URL
    var apiKey: String
    var model: String
    /// Profil (bot) vise : nil pour le bot principal, sinon `/p/<profil>/` devant chaque route.
    var profile: String? = nil
    /// Fournisseur du modele choisi dans le catalogue du Mac (`/api/model/options`). nil : raccourci
    /// `model_routes` ou saisie libre, le Mac resout seul le modele.
    var provider: String? = nil

    /// Racine des routes de l'API pour ce bot.
    var apiRoot: URL {
        guard let profile else { return baseURL }
        return baseURL.appendingPathComponent("p").appendingPathComponent(profile)
    }
}

struct ChatMessagePayload: Encodable, Equatable {
    let role: String
    let content: String
}

enum HermesError: LocalizedError, Equatable {
    case invalidBaseURL
    case unauthorized
    case http(status: Int, message: String)
    case server(String)
    case invalidResponse
    /// Adresse refusee par `ServerAddressValidator` : message fixe par categorie, jamais la saisie.
    case addressRefused(ServerAddressValidator.Refusal)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "Adresse du serveur invalide. Appaire l'iPhone avec ton Mac (réglages > Appairer avec un Mac) ou corrige l'adresse."
        case .unauthorized:
            return "Clé API refusée par le serveur. Vérifie la clé dans les réglages."
        case let .http(status, message):
            return message.isEmpty ? "Erreur HTTP \(status)." : "Erreur HTTP \(status) : \(message)"
        case let .server(message):
            return "Hermes : \(message)"
        case .invalidResponse:
            return "Réponse inattendue du serveur."
        case let .addressRefused(reason):
            return reason.message
        }
    }

    /// Refus du dossier de travail par le Mac (`invalid_cwd`) : chemin absent ou non absolu.
    var isInvalidCWD: Bool {
        guard case let .http(status, message) = self, status == 400 else { return false }
        return message.localizedCaseInsensitiveContains("cwd")
    }

    /// Message lisible pour n'importe quelle erreur reseau.
    static func describe(_ error: Error) -> String {
        if IrohTransportError.isNotPaired(error) { return IrohTransportError.notPairedMessage }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .dnsLookupFailed:
                return "Serveur injoignable. Vérifie que le Mac est allumé, que `hermes gateway` tourne et que l'iPhone a accès à Internet."
            case .notConnectedToInternet:
                // iOS renvoie aussi ce code quand l'acces « Reseau local » est refuse a l'app.
                return "Pas de connexion au serveur. Vérifie le réseau de l'iPhone et, pour une adresse locale, l'accès « Réseau local » de l'app (Réglages iOS > Confidentialité)."
            case .timedOut:
                return "Délai dépassé : le serveur ne répond plus."
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                return "Connexion HTTPS refusée (certificat). Utilise l'URL HTTPS fournie par ton Mac (par exemple celle de `tailscale serve`)."
            case .appTransportSecurityRequiresSecureConnection:
                return "iOS bloque le HTTP non chiffré vers cette adresse. Utilise l'URL HTTPS de ton Mac."
            default:
                return urlError.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

/// Client du serveur API compatible OpenAI de Hermes Agent.
struct HermesAPIClient {
    let session: URLSession

    init(session: URLSession = HermesAPIClient.makeSession()) {
        self.session = session
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        // Un agent peut reflechir ou executer des outils longtemps sans emettre de texte.
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 3600
        configuration.waitsForConnectivity = false
        // Adresses `hermes-iroh://` : toutes les requetes passent par iroh (le HTTPS ne change pas).
        configuration.protocolClasses = [IrohURLProtocol.self] + (configuration.protocolClasses ?? [])
        return URLSession(configuration: configuration)
    }

    /// Normalise l'adresse saisie : ajoute https:// si absent, retire le `/` final et un `/v1` final.
    static func normalizedBaseURL(_ raw: String) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        if value.lowercased().hasSuffix("/v1") { value.removeLast(3) }
        while value.hasSuffix("/") { value.removeLast() }

        // Adresse iroh : seulement `hermes-iroh://<64 hexa>` (le validateur donne le detail du refus).
        if value.lowercased().hasPrefix(IrohAddress.scheme + "://") {
            guard case let .success(normalized)? = IrohAddress.validate(value) else { return nil }
            return URL(string: normalized)
        }

        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    // MARK: - Modeles

    func listModels(configuration: HermesConfiguration) async throws -> [String] {
        var request = makeRequest(configuration: configuration, path: "v1/models")
        request.httpMethod = "GET"
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { throw HermesError.invalidResponse }
        return items.compactMap { $0["id"] as? String }
    }

    // MARK: - Conversations du Mac (/api/sessions)

    /// Plafond serveur de `limit` sur `/api/sessions`, et garde-fou sur le total charge (un Mac peut en avoir > 1000).
    static let sessionsPageSize = 200
    static let maxSessionsLoaded = 2_000

    /// Conversations du Mac, de la plus recemment active a la plus ancienne. Suit `has_more` page par page
    /// (`offset`) jusqu'a `maxSessions` : une seule page laissait l'iPhone loin de la liste du Mac.
    func listSessions(limit: Int = HermesAPIClient.sessionsPageSize, maxSessions: Int = HermesAPIClient.maxSessionsLoaded,
                      configuration: HermesConfiguration) async throws -> [RemoteSession] {
        let pageSize = max(1, min(limit, Self.sessionsPageSize))
        var result: [RemoteSession] = []
        var offset = 0
        while true {
            var components = URLComponents(
                url: configuration.apiRoot.appendingPathComponent("api/sessions"), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "limit", value: String(pageSize)),
                                      URLQueryItem(name: "offset", value: String(offset))]
            guard let url = components?.url else { throw HermesError.invalidBaseURL }
            var request = makeRequest(configuration: configuration, url: url)
            request.timeoutInterval = 20
            let (data, response) = try await session.data(for: request)
            try Self.validate(response, body: data)
            result += try RemoteSessionDecoder.sessions(from: data)
            // `limit` plus petit que la taille de page (ex. test de connexion) : une seule page voulue.
            guard limit >= pageSize, RemoteSessionDecoder.hasMore(in: data), result.count < maxSessions else { break }
            offset += pageSize
            if limit < Self.sessionsPageSize { break }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    /// Recherche dans les conversations du Mac. :8642 n'a pas de recherche plein texte (seul `title=` existe,
    /// en egalite exacte) : on charge les conversations (paginees) et on filtre ici (titre, apercu), sans casse ni accents.
    func searchSessions(query: String, configuration: HermesConfiguration) async throws -> [RemoteSession] {
        let all = try await listSessions(configuration: configuration)
        return all.filter { $0.matches(query: query) }
    }

    /// « Bot Chat » d'un bot : conversation principale, masquee de la liste ordinaire
    /// (`/api/sessions?title=Bot Chat&include_hidden=true`, titre exact). Nil s'il n'existe pas.
    func botChatSession(configuration: HermesConfiguration) async throws -> RemoteSession? {
        var components = URLComponents(
            url: configuration.apiRoot.appendingPathComponent("api/sessions"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "title", value: Bot.botChatTitle),
                                  URLQueryItem(name: "include_hidden", value: "true"),
                                  URLQueryItem(name: "limit", value: "1")]
        guard let url = components?.url else { throw HermesError.invalidBaseURL }
        var request = makeRequest(configuration: configuration, url: url)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return try RemoteSessionDecoder.sessions(from: data, includeHidden: true)
            .first { $0.title == Bot.botChatTitle }
    }

    /// Fil d'une conversation du Mac, dans l'ordre (500 derniers messages au plus).
    func sessionTranscript(id: String, model: String?, configuration: HermesConfiguration) async throws -> [ChatMessage] {
        var components = URLComponents(
            url: configuration.apiRoot.appendingPathComponent("api/sessions/\(id)/messages"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "500"),
                                  URLQueryItem(name: "order", value: "latest")]
        guard let url = components?.url else { throw HermesError.invalidBaseURL }
        var request = makeRequest(configuration: configuration, url: url)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return try RemoteSessionDecoder.transcript(from: data, model: model)
    }

    // MARK: - Chat en streaming

    func streamChat(
        messages: [ChatMessagePayload],
        configuration: HermesConfiguration
    ) -> AsyncThrowingStream<HermesStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeChatRequest(messages: messages, configuration: configuration)
                    let (bytes, response) = try await session.bytes(for: request)

                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 4096 { break }
                        }
                        try Self.validate(response, body: body)
                    }

                    var lines = LineBuffer()
                    var parser = SSEParser()

                    func handle(_ line: String) throws -> Bool {
                        guard let event = parser.parse(line: line) else { return false }
                        return try emit(event)
                    }

                    func emit(_ event: SSEEvent) throws -> Bool {
                        for decoded in HermesEventDecoder.decode(event) {
                            if case let .serverError(message) = decoded {
                                throw HermesError.server(message)
                            }
                            continuation.yield(decoded)
                            if case .done = decoded { return true }
                        }
                        return false
                    }

                    for try await byte in bytes {
                        guard let line = lines.append(byte) else { continue }
                        if try handle(line) {
                            continuation.finish()
                            return
                        }
                    }

                    if let rest = lines.flush() { _ = try handle(rest) }
                    if let last = parser.finish() { _ = try emit(last) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Executions (/v1/runs)

    /// Lance une execution sur le Mac et renvoie son identifiant tout de suite.
    /// Contrairement a `/v1/chat/completions`, l'agent continue si l'app perd la connexion
    /// (arriere-plan, reseau) : on reprend ensuite le flux ou on lit le resultat.
    func startRun(
        input: String,
        history: [ChatMessagePayload],
        instructions: String?,
        idempotencyKey: String,
        sessionID: String? = nil,
        cwd: String? = nil,
        imageDataURLs: [String] = [],
        configuration: HermesConfiguration
    ) async throws -> String {
        let input = RunInput(text: input, imageDataURLs: imageDataURLs)
        do {
            return try await postRun(input: input, history: history, instructions: instructions,
                                     idempotencyKey: idempotencyKey, sessionID: sessionID, cwd: cwd,
                                     configuration: configuration)
        } catch let error as HermesError where cwd != nil && error.isInvalidCWD {
            // Dossier absent sur le Mac : la demande part quand meme, sans dossier de travail.
            return try await postRun(input: input, history: history, instructions: instructions,
                                     idempotencyKey: idempotencyKey, sessionID: sessionID, cwd: nil,
                                     configuration: configuration)
        }
    }

    /// Corps de `POST /v1/runs`. `cwd` (dossier du projet) range la session sous son projet
    /// dans le desktop et y fait travailler l'agent ; un Mac qui ne le connait pas l'ignore.
    struct RunBody: Encodable {
        let model: String
        let provider: String?
        let input: RunInput
        let conversation_history: [ChatMessagePayload]?
        let instructions: String?
        let session_id: String?
        let cwd: String?
    }

    private func postRun(
        input: RunInput,
        history: [ChatMessagePayload],
        instructions: String?,
        idempotencyKey: String,
        sessionID: String?,
        cwd: String?,
        configuration: HermesConfiguration
    ) async throws -> String {
        var request = makeRequest(configuration: configuration, path: "v1/runs")
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Un renvoi apres une perte de reponse ne lance pas une seconde execution.
        request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONEncoder().encode(RunBody(
            model: configuration.model, provider: configuration.provider, input: input,
            // Session du Mac : il recharge lui-meme l'historique, qu'on ne renvoie pas.
            conversation_history: sessionID != nil || history.isEmpty ? nil : history,
            instructions: instructions,
            session_id: sessionID,
            cwd: cwd
        ))
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runID = json["run_id"] as? String, !runID.isEmpty
        else { throw HermesError.invalidResponse }
        return runID
    }

    /// Flux d'evenements d'une execution, repris apres `lastSeq`.
    /// Echoue avec `RunStreamGone` si le Mac n'a plus ce flux : lire alors `runStatus`.
    func runEvents(
        runID: String,
        after lastSeq: Int?,
        configuration: HermesConfiguration
    ) -> AsyncThrowingStream<(seq: Int?, event: RunEvent, date: Date?), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = makeRequest(configuration: configuration, path: "v1/runs/\(runID)/events")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let lastSeq { request.setValue(String(lastSeq), forHTTPHeaderField: "Last-Event-ID") }
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        if http.statusCode == 404 { throw RunStreamGone() }
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count >= 4096 { break }
                        }
                        try Self.validate(response, body: body)
                    }
                    var lines = LineBuffer()
                    var parser = SSEParser()
                    func emit(_ event: SSEEvent?) {
                        guard let event else { return }
                        let decoded = RunEventDecoder.decode(event)
                        if let item = decoded.event { continuation.yield((decoded.seq, item, decoded.date)) }
                    }
                    for try await byte in bytes {
                        guard let line = lines.append(byte) else { continue }
                        emit(parser.parse(line: line))
                    }
                    if let rest = lines.flush() { emit(parser.parse(line: rest)) }
                    emit(parser.finish())
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Statut d'une execution ; `nil` si le Mac ne la connait plus (expiree, redemarrage).
    func runStatus(runID: String, configuration: HermesConfiguration) async throws -> RunOutcome? {
        var request = makeRequest(configuration: configuration, path: "v1/runs/\(runID)")
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return nil }
        try Self.validate(response, body: data)
        return try RunEventDecoder.status(from: data)
    }

    func stopRun(runID: String, configuration: HermesConfiguration) async throws {
        var request = makeRequest(configuration: configuration, path: "v1/runs/\(runID)/stop")
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 { return }
        try Self.validate(response, body: data)
    }

    // MARK: - Requetes

    func makeRequest(configuration: HermesConfiguration, path: String) -> URLRequest {
        makeRequest(configuration: configuration, url: configuration.apiRoot.appendingPathComponent(path))
    }

    func makeRequest(configuration: HermesConfiguration, url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        let key = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func makeChatRequest(
        messages: [ChatMessagePayload],
        configuration: HermesConfiguration
    ) throws -> URLRequest {
        struct Body: Encodable {
            let model: String
            let provider: String?
            let messages: [ChatMessagePayload]
            let stream: Bool
        }

        var request = makeRequest(configuration: configuration, path: "v1/chat/completions")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            Body(model: configuration.model, provider: configuration.provider, messages: messages, stream: true)
        )
        return request
    }

    static func validate(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw HermesError.invalidResponse }
        guard !(200..<300).contains(http.statusCode) else { return }
        if http.statusCode == 401 || http.statusCode == 403 { throw HermesError.unauthorized }

        var message = String(decoding: body, as: UTF8.self)
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let text = error["message"] as? String {
                message = text
            } else if let text = json["error"] as? String {
                message = text
            } else if let text = json["detail"] as? String {
                message = text
            }
        }
        throw HermesError.http(status: http.statusCode, message: String(message.prefix(300)))
    }
}
