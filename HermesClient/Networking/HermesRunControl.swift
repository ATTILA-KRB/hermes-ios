import Foundation

// Controle d'un run en cours : approbations, clarifications, consignes.
//
// Formes observées dans le gateway Hermes :
// - api_server.py l.84-102 : `_approval_request_event` = donnees de la demande (`command`, `description`
//   expurgees, `pattern_key`, `request_id`, `allow_session`, `allow_permanent`, `smart_denied`) + enveloppe
//   `_run_event` (`event`, `run_id`, `timestamp`) + `choices` (once/session/always/deny, filtres).
// - api_server_runs.py l.263-265 : enveloppe `_run_event`. l.1039-1050 : le run passe a
//   `waiting_for_approval` et `GET /v1/runs/{id}` porte alors `approval` (= l'evenement).
// - api_server_runs.py l.1396-1450 : `POST /v1/runs/{id}/approval`, corps `{"choice", "request_id"?}`
//   (choix canoniques once/session/always/deny) -> `{"object":"hermes.run.approval_response",...}` ;
//   erreurs 400 `invalid_approval_choice`/`invalid_approval_request`, 409 `approval_not_active`
//   (aucune session d'approbation) et `approval_not_pending` (deja repondu).
// - api_server_runs.py l.1462-1470 + api_server_authority_runs.py l.119-140 (`respond_run`) : avec
//   l'autorite de sessions, approval ET clarify exigent EXACTEMENT `{request_id, execution_generation,
//   choice|answer}` ; refus 409 `stale_generation` / `approval_not_pending`, 404 `not_found`, 400 `invalid_params`.
// - gateway/session_pending_controls.py l.14-48 : evenements `approval.request` / `clarify.request`
//   (`prompt_id`, `execution_generation`, `command`, `description`, `choices`, `question`, `multi_select`)
//   et `approval.settled` / `clarify.settled` (`prompt_id`).
// - api_server_authority_runs.py l.94-95 : statut `waiting_for_approval` + `pending_controls`.
// - api_server_runs.py l.1473-1545 : `POST /v1/runs/{id}/steer`, corps `{"input"}` -> `{"accepted":true}` ;
//   409 `run_not_accepting_steer` (run pas en `running`), 409 `steer_not_accepted`, 400 `invalid_steer_input`.

/// Demande de l'agent qui attend l'utilisateur (approbation ou question).
struct PendingControl: Codable, Equatable {
    enum Kind: String, Codable { case approval, clarify }

    var kind: Kind
    /// `request_id` (flux `/v1/runs`) ou `prompt_id` (autorite de sessions).
    var requestID: String?
    var generation: Int?
    /// Commande et description telles que le serveur les a expurgees.
    var command: String?
    var detail: String?
    var question: String?
    var choices: [String]
    var multiSelect: Bool?

    static let approvalChoices = ["once", "session", "always", "deny"]
    static let fallbackApprovalChoices = ["once", "deny"]

    init(kind: Kind, requestID: String? = nil, generation: Int? = nil, command: String? = nil,
         detail: String? = nil, question: String? = nil, choices: [String] = [], multiSelect: Bool? = nil) {
        self.kind = kind
        self.requestID = requestID
        self.generation = generation
        self.command = command
        self.detail = detail
        self.question = question
        self.choices = choices
        self.multiSelect = multiSelect
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .approval
        requestID = try c.decodeIfPresent(String.self, forKey: .requestID)
        generation = try c.decodeIfPresent(Int.self, forKey: .generation)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        question = try c.decodeIfPresent(String.self, forKey: .question)
        choices = try c.decodeIfPresent([String].self, forKey: .choices) ?? []
        multiSelect = try c.decodeIfPresent(Bool.self, forKey: .multiSelect)
    }

    /// Choix d'approbation proposables, dans l'ordre d'affichage (jamais un choix que le serveur n'a pas permis).
    var approvalOptions: [String] {
        let offered = choices.isEmpty ? Self.fallbackApprovalChoices : choices
        let kept = Self.approvalChoices.filter(offered.contains)
        return kept.isEmpty ? Self.fallbackApprovalChoices : kept
    }

    // MARK: - Decodage tolerant

    /// `name` : nom d'evenement SSE (`approval.request`, `clarify.request`) a defaut de champ `event`/`kind`.
    static func from(json: [String: Any], name: String? = nil) -> PendingControl? {
        let rawKind = (json["kind"] as? String) ?? name.map { $0.hasPrefix("clarify") ? "clarify" : "approval" } ?? "approval"
        guard let kind = Kind(rawValue: rawKind) else { return nil }
        let strings = (json["choices"] as? [Any])?.compactMap { $0 as? String } ?? []
        return PendingControl(
            kind: kind,
            requestID: (json["request_id"] as? String)?.nilIfEmpty ?? (json["prompt_id"] as? String)?.nilIfEmpty,
            generation: json["execution_generation"] as? Int,
            command: (json["command"] as? String)?.nilIfEmpty,
            detail: (json["description"] as? String)?.nilIfEmpty,
            question: (json["question"] as? String)?.nilIfEmpty,
            choices: strings,
            multiSelect: json["multi_select"] as? Bool)
    }

    /// Demande en attente lue sur `GET /v1/runs/{id}` : champ `approval` (flux `/v1/runs`) ou
    /// `pending_controls` (autorite de sessions). Statut `waiting_for_approval` sans detail : demande anonyme
    /// (le serveur la resout alors dans l'ordre d'arrivee).
    static func fromStatus(json: [String: Any]) -> PendingControl? {
        if let approval = json["approval"] as? [String: Any],
           let control = from(json: approval, name: "approval.request") {
            return control
        }
        if let list = json["pending_controls"] as? [[String: Any]],
           let first = list.compactMap({ from(json: $0) }).first {
            return first
        }
        if (json["status"] as? String) == "waiting_for_approval" {
            return PendingControl(kind: .approval)
        }
        return nil
    }
}

/// Trace figee d'une decision (« Autorisé une fois »).
struct ControlRecord: Codable, Equatable {
    var text: String
    var denied: Bool?
}

enum ControlSummary {
    static func approval(_ choice: String) -> ControlRecord {
        switch choice {
        case "once": ControlRecord(text: "Autorisé une fois")
        case "session": ControlRecord(text: "Autorisé pour la session")
        case "always": ControlRecord(text: "Toujours autorisé")
        default: ControlRecord(text: "Refusé", denied: true)
        }
    }

    static func answer(_ text: String) -> ControlRecord {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ControlRecord(text: trimmed.isEmpty ? "Question ignorée" : "Réponse envoyée : « \(String(trimmed.prefix(80))) »")
    }

    static let handledElsewhere = ControlRecord(text: "Traité sur le Mac")
}

/// Refus du Mac sur une action de controle, dit en clair.
struct RunControlError: LocalizedError, Equatable {
    var status: Int
    var code: String?
    var serverMessage: String

    var errorDescription: String? {
        switch (status, code) {
        case (404, _):
            return "Cette exécution est terminée : il n’y a plus rien à décider."
        case (409, "run_not_accepting_steer"):
            return "L’agent n’accepte pas de consigne pour le moment (réponse terminée ou en pause)."
        case (409, "steer_not_accepted"):
            return "L’agent n’a pas pris la consigne en compte."
        case (409, _):
            return "Cette demande a déjà reçu une réponse ou n’est plus en attente."
        case (400, "invalid_steer_input"):
            return "La consigne est vide."
        default:
            return "Le Mac a refusé la requête (erreur \(status))."
        }
    }

    /// La demande n'existe plus : la carte peut se figer au lieu de rester cliquable.
    var isSettled: Bool {
        status == 404 || (status == 409 && code != "run_not_accepting_steer" && code != "steer_not_accepted")
    }
}

extension HermesAPIClient {
    /// `POST /v1/runs/{id}/approval`. Les champs absents ne sont pas envoyes : l'autorite de sessions
    /// exige `request_id` + `execution_generation`, le flux `/v1/runs` accepte `choice` seul.
    func respondToApproval(runID: String, choice: String, requestID: String?, generation: Int?,
                           configuration: HermesConfiguration) async throws {
        var body: [String: Any] = ["choice": choice]
        if let requestID { body["request_id"] = requestID }
        if let generation { body["execution_generation"] = generation }
        try await postRunControl(runID: runID, action: "approval", body: body, configuration: configuration)
    }

    /// `POST /v1/runs/{id}/clarify` : `{request_id, execution_generation, answer}`.
    func answerClarification(runID: String, answer: String, requestID: String?, generation: Int?,
                             configuration: HermesConfiguration) async throws {
        var body: [String: Any] = ["answer": answer]
        if let requestID { body["request_id"] = requestID }
        if let generation { body["execution_generation"] = generation }
        try await postRunControl(runID: runID, action: "clarify", body: body, configuration: configuration)
    }

    /// `POST /v1/runs/{id}/steer` : `{"input": texte}`.
    func steerRun(runID: String, text: String, configuration: HermesConfiguration) async throws {
        try await postRunControl(runID: runID, action: "steer", body: ["input": text], configuration: configuration)
    }

    private func postRunControl(runID: String, action: String, body: [String: Any],
                                configuration: HermesConfiguration) async throws {
        var request = makeRequest(configuration: configuration, path: "v1/runs/\(runID)/\(action)")
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HermesError.invalidResponse }
        guard !(200..<300).contains(http.statusCode) else { return }
        if http.statusCode == 401 || http.statusCode == 403 { throw HermesError.unauthorized }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        throw RunControlError(status: http.statusCode, code: error?["code"] as? String,
                              serverMessage: String((error?["message"] as? String ?? "").prefix(200)))
    }
}
