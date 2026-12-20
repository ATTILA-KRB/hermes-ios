import Foundation

/// Conversation enregistree sur le Mac (`GET /api/sessions`) : desktop, terminal, autres clients.
struct RemoteSession: Equatable {
    var id: String
    var source: String
    var title: String?
    var preview: String?
    var model: String?
    var startedAt: Date
    var lastActive: Date
    var messageCount: Int

    /// Titre affiche : titre du Mac, sinon debut du premier message.
    var displayTitle: String {
        for candidate in [title, preview] {
            let line = candidate?
                .split(whereSeparator: \.isNewline).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !line.isEmpty { return line.count > 60 ? String(line.prefix(60)) + "…" : line }
        }
        return Conversation.untitled
    }
}

extension RemoteSession {
    /// Recherche sans casse ni accents dans le titre, l'apercu et le modele ; requete vide = tout.
    func matches(query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return [title, preview, model].contains { $0?.range(of: needle, options: options) != nil }
    }
}

/// Decodage des reponses `/api/sessions` du serveur API Hermes.
///
/// Format observe (Hermes, nov. 2026) : liste `{"data":[{"id","source","title","preview","model",
/// "started_at","last_active","message_count","archived","hidden",…}],"has_more":…}` ;
/// messages `{"data":[{"role":"user|assistant|tool|session_meta","content":"…",
/// "tool_calls":[{"id","function":{"name"}}],"timestamp":…,"display_kind":null|"hidden"|"steer"|…}]}`.
enum RemoteSessionDecoder {
    /// `includeHidden` : garde les sessions masquees (le « Bot Chat » d'un bot est masque de la
    /// liste du desktop, qui l'affiche a part).
    static func sessions(from data: Data, includeHidden: Bool = false) throws -> [RemoteSession] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { throw HermesError.invalidResponse }
        return items.compactMap { session($0, includeHidden: includeHidden) }
    }

    /// `has_more` de la reponse : d'autres pages existent apres celle-ci.
    static func hasMore(in data: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["has_more"] as? Bool ?? false
    }

    private static func session(_ item: [String: Any], includeHidden: Bool) -> RemoteSession? {
        guard let id = item["id"] as? String, !id.isEmpty else { return nil }
        // Archivees ou masquees sur le Mac : absentes de l'iPhone aussi.
        if item["archived"] as? Bool == true || (!includeHidden && item["hidden"] as? Bool == true) { return nil }
        let started = date(item["started_at"]) ?? Date()
        return RemoteSession(
            id: id,
            source: (item["source"] as? String)?.nilIfEmpty ?? "mac",
            title: (item["title"] as? String)?.nilIfEmpty,
            preview: (item["preview"] as? String)?.nilIfEmpty,
            model: (item["model"] as? String)?.nilIfEmpty,
            startedAt: started,
            lastActive: date(item["last_active"]) ?? started,
            messageCount: item["message_count"] as? Int ?? 0)
    }

    /// Fil lisible d'une session : demandes et reponses, outils rattaches a la reponse de leur tour.
    /// Les messages techniques (resultats d'outils, notifications internes, messages masques) sont ignores.
    static func transcript(from data: Data, model: String? = nil) throws -> [ChatMessage] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { throw HermesError.invalidResponse }

        var result: [ChatMessage] = []
        // Resultats d'outils, rattaches a leur appel par `tool_call_id`.
        var toolResults: [String: String] = [:]
        for item in items where item["role"] as? String == "tool" {
            if let id = item["tool_call_id"] as? String, let content = item["content"] as? String {
                toolResults[id] = ToolPayload.clip(content)
            }
        }
        /// Outils appeles depuis la derniere demande, en attente d'une reponse de l'agent.
        var pendingTools: [ToolActivity] = []
        /// Index de la reponse de l'agent du tour en cours.
        var answerIndex: Int?

        func closeTurn() {
            if !pendingTools.isEmpty {
                if let answerIndex {
                    result[answerIndex].tools += pendingTools
                } else {
                    result.append(ChatMessage(role: .assistant, text: "", tools: pendingTools, model: model))
                }
                pendingTools = []
            }
            answerIndex = nil
        }

        for item in items {
            let kind = item["display_kind"] as? String
            let text = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard isVisible(kind: kind, text: text) else { continue }
            let at = date(item["timestamp"])
            switch item["role"] as? String {
            case "user":
                guard !text.isEmpty else { continue }
                // Une consigne en cours de tour (steer) ne clot pas le tour.
                if kind != "steer" { closeTurn() }
                result.append(ChatMessage(role: .user, text: text, startedAt: at))
            case "assistant":
                for call in item["tool_calls"] as? [[String: Any]] ?? [] {
                    let function = call["function"] as? [String: Any]
                    let name = (function?["name"] as? String)?.nilIfEmpty ?? "Outil"
                    let arguments = ToolPayload.arguments(function?["arguments"])
                    let key = call["id"] as? String
                    var activity = ToolActivity(key: key, tool: name, detail: arguments.map(ToolPayload.summary),
                                                isFinished: true, startedAt: at)
                    activity.arguments = arguments
                    activity.result = key.flatMap { toolResults[$0] }
                    pendingTools.append(activity)
                }
                guard !text.isEmpty else { continue }
                if let answerIndex, answerIndex == result.indices.last {
                    // Commentaires successifs d'un meme tour : une seule reponse.
                    result[answerIndex].text += "\n\n" + text
                    result[answerIndex].tools += pendingTools
                } else {
                    result.append(ChatMessage(role: .assistant, text: text, tools: pendingTools,
                                              model: model, startedAt: at))
                    answerIndex = result.count - 1
                }
                pendingTools = []
            default:
                continue
            }
        }
        closeTurn()
        return result
    }

    /// Pied de page que le gateway ajoute a chaque notification qu'il injecte comme message utilisateur.
    static let internalNotificationMarker = "[INTERNAL NOTIFICATION"

    /// Les demandes envoyees par `/v1/runs` sont enregistrees avec `display_kind` a
    /// `internal_notification` (Hermes, nov. 2026) : seules celles qui portent le pied de page
    /// du gateway sont de vraies notifications a masquer.
    private static func isVisible(kind: String?, text: String) -> Bool {
        switch kind {
        case nil, "steer": true
        case "internal_notification": !text.contains(internalNotificationMarker)
        default: false
        }
    }

    private static func date(_ value: Any?) -> Date? {
        switch value {
        case let seconds as Double: Date(timeIntervalSince1970: seconds)
        case let seconds as Int: Date(timeIntervalSince1970: TimeInterval(seconds))
        default: nil
        }
    }
}

/// Arguments et resultats d'outils d'une session : texte lisible, borne pour rester leger sur iPhone.
enum ToolPayload {
    static let maxLength = 4_000

    static func clip(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > maxLength ? String(trimmed.prefix(maxLength)) + "\n…" : trimmed
    }

    /// Arguments : chaine JSON (forme OpenAI) ou objet deja decode. JSON mis en forme, sinon texte brut.
    static func arguments(_ value: Any?) -> String? {
        var object: Any? = value
        if let raw = value as? String {
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            object = try? JSONSerialization.jsonObject(with: Data(raw.utf8))
            if object == nil { return clip(raw) }
        }
        guard let object, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text == "{\n\n}" || text == "{}" ? nil : clip(text)
    }

    /// Resume d'une ligne (carte repliee) : valeur du premier champ parlant, sinon debut du JSON.
    static func summary(_ arguments: String) -> String {
        if let object = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] {
            for key in ["command", "path", "file_path", "query", "url", "pattern", "name", "prompt", "text"] {
                if let value = object[key] as? String, !value.isEmpty { return oneLine(value) }
            }
            if let first = object.keys.sorted().first, let value = object[first] { return oneLine("\(first): \(value)") }
        }
        return oneLine(arguments)
    }

    private static func oneLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 140 ? String(line.prefix(140)) + "…" : line
    }
}
