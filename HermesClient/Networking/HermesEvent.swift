import Foundation

/// Progression d'un outil execute par l'agent Hermes.
///
/// Format observe (Hermes, nov. 2026) : `event: hermes.tool.progress` puis
/// `{"tool","emoji","label","toolCallId","status":"running"}`, suivi d'un
/// `{"tool","toolCallId","status":"completed"}`. Le decodage reste
/// volontairement tolerant et garde le JSON brut pour le debug.
struct ToolProgress: Equatable {
    var id: String?
    var tool: String?
    var status: String?
    var message: String?
    var raw: String
}

/// Ce que l'app comprend du flux renvoye par `/v1/chat/completions`.
enum HermesStreamEvent: Equatable {
    case textDelta(String)
    case toolProgress(ToolProgress)
    case finished(reason: String)
    case serverError(String)
    case done
}

enum HermesEventDecoder {
    static let toolProgressName = "hermes.tool.progress"

    static func decode(_ event: SSEEvent) -> [HermesStreamEvent] {
        let data = event.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if data == "[DONE]" { return [.done] }

        let parsed = try? JSONSerialization.jsonObject(with: Data(data.utf8))
        guard let json = parsed as? [String: Any] else {
            // Evenement outil avec une charge non JSON : on l'affiche tel quel.
            if event.event == toolProgressName, !data.isEmpty {
                return [.toolProgress(ToolProgress(id: nil, tool: nil, status: nil, message: data, raw: data))]
            }
            return []
        }

        if event.event == toolProgressName || isToolProgressObject(json) {
            return [.toolProgress(toolProgress(from: json, raw: data))]
        }

        if let error = json["error"] {
            return [.serverError(errorMessage(from: error))]
        }

        var result: [HermesStreamEvent] = []
        if let choices = json["choices"] as? [[String: Any]] {
            for choice in choices {
                if let delta = choice["delta"] as? [String: Any],
                   let content = delta["content"] as? String,
                   !content.isEmpty {
                    result.append(.textDelta(content))
                }
                if let reason = choice["finish_reason"] as? String {
                    result.append(.finished(reason: reason))
                }
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func isToolProgressObject(_ json: [String: Any]) -> Bool {
        (json["type"] as? String) == toolProgressName || (json["object"] as? String) == toolProgressName
    }

    private static func toolProgress(from json: [String: Any], raw: String) -> ToolProgress {
        // Certaines implementations imbriquent la charge utile dans "data".
        let payload = (json["data"] as? [String: Any]) ?? json
        let toolValue = payload["tool"]
        let nestedTool = toolValue as? [String: Any]

        let tool = (toolValue as? String)
            ?? string(nestedTool, keys: ["name"])
            ?? string(payload, keys: ["name", "tool_name", "function"])
        let detail = string(payload, keys: ["message", "label", "preview", "description", "detail", "args", "arguments"])
        let emoji = string(payload, keys: ["emoji"])

        return ToolProgress(
            id: string(payload, keys: ["toolCallId", "id", "tool_call_id", "call_id"]),
            tool: tool,
            status: string(payload, keys: ["status", "state", "phase"]),
            message: [emoji, detail].compactMap { $0 }.joined(separator: " ").nilIfEmpty,
            raw: raw
        )
    }

    private static func string(_ dict: [String: Any]?, keys: [String]) -> String? {
        guard let dict else { return nil }
        for key in keys {
            switch dict[key] {
            case let value as String where !value.isEmpty:
                return value
            case let value as NSNumber:
                return value.stringValue
            case let value as [String: Any]:
                if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
                    return String(decoding: data, as: UTF8.self)
                }
            default:
                continue
            }
        }
        return nil
    }

    private static func errorMessage(from error: Any) -> String {
        if let message = error as? String { return message }
        if let dict = error as? [String: Any], let message = dict["message"] as? String { return message }
        return "Erreur inconnue renvoyée par Hermes."
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
