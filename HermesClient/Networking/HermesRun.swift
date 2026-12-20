import Foundation

/// Le Mac ne garde le flux d'une execution que quelques minutes ; son statut reste lisible plus longtemps.
struct RunStreamGone: Error {}

/// Fin d'une execution `/v1/runs`, lue sur l'evenement `run.<statut>` ou sur `GET /v1/runs/{id}`.
struct RunOutcome: Equatable {
    var status: String
    var output: String?
    var error: String?
    /// Demande qui attend l'utilisateur (statut `waiting_for_approval` ou `pending_controls`).
    var pending: PendingControl?

    static let terminalStatuses: Set<String> = ["completed", "failed", "cancelled", "interrupted"]
    var isTerminal: Bool { Self.terminalStatuses.contains(status) }
}

/// Ce que l'app comprend du flux `GET /v1/runs/{id}/events`.
///
/// Format observe (Hermes, nov. 2026) : `id: <seq>` puis
/// `data: {"event":"message.delta","delta":"…","seq":2}`,
/// `{"event":"tool.started","tool":"terminal","preview":"pwd","tool_call_id":"toolu_…"}`,
/// `{"event":"tool.completed","tool":"terminal","error":false,"tool_call_id":"toolu_…"}`,
/// `{"event":"run.completed","output":"…"}` (ou `run.failed` + `error`, `run.cancelled`).
enum RunEvent: Equatable {
    case delta(String)
    case tool(ToolProgress)
    case finished(RunOutcome)
    /// Le serveur n'a plus le debut du flux : le texte final viendra de `output`.
    case truncated
    /// `approval.request` ou `clarify.request` : le run attend une decision de l'utilisateur.
    case controlRequest(PendingControl)
    /// `approval.responded` / `approval.settled` / `clarify.settled` : la demande est reglee (par l'app ou ailleurs).
    case controlSettled(requestID: String?, choice: String?)
}

enum RunEventDecoder {
    /// Renvoie le numero de sequence (pour reprendre le flux), l'evenement reconnu et sa date
    /// cote Mac : un flux rejoue apres coup garde ainsi des durees exactes.
    static func decode(_ event: SSEEvent) -> (seq: Int?, event: RunEvent?, date: Date?) {
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] else {
            return (event.id.flatMap(Int.init), nil, nil)
        }
        let seq = (json["seq"] as? Int) ?? event.id.flatMap(Int.init)
        let name = json["event"] as? String ?? event.event ?? ""
        let date = (json["timestamp"] as? Double).map(Date.init(timeIntervalSince1970:))
        return (seq, decode(name: name, json: json, raw: data), date)
    }

    private static func decode(name: String, json: [String: Any], raw: String) -> RunEvent? {
        switch name {
        case "message.delta":
            guard let delta = json["delta"] as? String, !delta.isEmpty else { return nil }
            return .delta(delta)
        case "tool.started":
            return .tool(ToolProgress(id: json["tool_call_id"] as? String, tool: json["tool"] as? String,
                                      status: "running", message: (json["preview"] as? String)?.nilIfEmpty,
                                      raw: raw))
        case "tool.completed":
            let failed = (json["error"] as? Bool) == true
            return .tool(ToolProgress(id: json["tool_call_id"] as? String, tool: json["tool"] as? String,
                                      status: failed ? "failed" : "completed", message: nil, raw: raw))
        case "replay.truncated":
            return .truncated
        case "approval.request", "clarify.request":
            return PendingControl.from(json: json, name: name).map(RunEvent.controlRequest)
        case "approval.responded", "approval.settled", "clarify.settled":
            let id = (json["request_id"] as? String)?.nilIfEmpty ?? (json["prompt_id"] as? String)?.nilIfEmpty
            return .controlSettled(requestID: id, choice: json["choice"] as? String)
        case let name where name.hasPrefix("run."):
            let status = String(name.dropFirst(4))
            guard RunOutcome.terminalStatuses.contains(status) else { return nil }
            return .finished(outcome(status: status, json: json))
        default:
            return nil
        }
    }

    /// Lecture de `GET /v1/runs/{id}`.
    static func status(from data: Data) throws -> RunOutcome {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let status = json["status"] as? String
        else { throw HermesError.invalidResponse }
        return outcome(status: status, json: json)
    }

    private static func outcome(status: String, json: [String: Any]) -> RunOutcome {
        let error: String? = switch json["error"] {
        case let text as String: text.nilIfEmpty
        case let dict as [String: Any]: (dict["message"] as? String)?.nilIfEmpty
        default: nil
        }
        return RunOutcome(status: status, output: json["output"] as? String, error: error,
                          pending: PendingControl.fromStatus(json: json))
    }
}

extension ChatMessage {
    static let runInterruptedText = "Exécution interrompue sur le Mac (gateway redémarré)."
    static let runLostText = "Résultat introuvable sur le Mac : l’exécution a expiré ou le gateway a redémarré."

    /// Applique un evenement du flux d'execution.
    mutating func apply(_ event: RunEvent, seq: Int?, at date: Date = Date()) {
        if let seq { lastSeq = max(lastSeq ?? -1, seq) }
        switch event {
        case let .delta(text):
            // Le serveur ouvre souvent la reponse par des sauts de ligne.
            self.text += self.text.isEmpty ? String(text.drop(while: \.isNewline)) : text
        case let .tool(progress):
            applyToolProgress(progress, at: date)
        case let .finished(outcome):
            settle(outcome, at: date)
        case .truncated:
            break
        case let .controlRequest(control):
            if isStreaming { pendingControl = control }
        case let .controlSettled(requestID, choice):
            settleControl(requestID: requestID, choice: choice)
        }
    }

    /// La demande est reglee ailleurs (autre appareil, Mac) ou par nous : l'encart se fige en resume.
    mutating func settleControl(requestID: String?, choice: String?) {
        guard let pending = pendingControl else { return }
        if let requestID, let known = pending.requestID, requestID != known { return }
        let record: ControlRecord
        if pending.kind == .approval, let choice { record = ControlSummary.approval(choice) } else {
            record = ControlSummary.handledElsewhere
        }
        resolveControl(record)
    }

    /// Fige la demande en cours en resume. Sans effet s'il n'y a plus de demande (evenement deja applique).
    mutating func resolveControl(_ record: ControlRecord, requestID: String? = nil) {
        guard let pending = pendingControl else { return }
        if let requestID, let known = pending.requestID, requestID != known { return }
        pendingControl = nil
        controlLog = (controlLog ?? []) + [record]
    }

    /// Applique ce que dit `GET /v1/runs/{id}` d'une execution non terminee.
    mutating func applyLiveStatus(_ outcome: RunOutcome) {
        guard isStreaming, !outcome.isTerminal else { return }
        if let pending = outcome.pending {
            if pendingControl?.requestID != pending.requestID || pendingControl == nil { pendingControl = pending }
        } else if outcome.status == "running" {
            pendingControl = nil
        }
    }

    /// Fige la reponse sur l'issue de l'execution. `date` a nil : issue constatee apres coup
    /// (app revenue au premier plan), la duree mesuree n'est alors pas fiable.
    mutating func settle(_ outcome: RunOutcome, at date: Date?) {
        guard isStreaming else { return }
        isStreaming = false
        pendingControl = nil
        let completed = outcome.status == "completed"
        finishTools(at: date, cut: !completed)
        if let startedAt, let date {
            seconds = max(0, date.timeIntervalSince(startedAt))
        }
        switch outcome.status {
        case "completed":
            // `output` est la reponse finale ; les deltas peuvent manquer (flux expire) ou
            // contenir des commentaires intermediaires.
            let output = outcome.output?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !output.isEmpty, !text.contains(output) {
                text = output
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, tools.isEmpty {
                text = "(réponse vide)"
            }
        case "cancelled":
            wasStopped = true
        case "interrupted":
            errorText = outcome.error ?? Self.runInterruptedText
        default:
            errorText = outcome.error ?? "Échec de l’exécution sur le Mac."
        }
    }
}
