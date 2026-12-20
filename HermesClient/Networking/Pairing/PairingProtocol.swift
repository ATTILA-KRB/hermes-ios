import Foundation

/// Messages de l'ALPN `hermes-pair/1` : un JSON UTF-8 envoye (flux termine), un JSON recu. PUR : aucun reseau.
enum PairingProtocol {
    /// Plafond de la reponse lue (contrat : 16 Kio) et delai de l'echange complet.
    static let maxResponseBytes = 16 * 1024
    static let timeout: TimeInterval = 20
    static let maxNameLength = 64

    /// `{"v":1,"code":"…","name":"…"}` ; le nom est tronque a 64 caracteres, « iPhone » s'il est vide.
    static func encodeRequest(code: String, deviceName: String) -> Data {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "iPhone" : String(trimmed.prefix(maxNameLength))
        let object: [String: Any] = ["v": 1, "code": code, "name": name]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    struct Grant: Equatable {
        let apiKey: String
        let mgmtToken: String?
        let macName: String?
    }

    /// Erreurs du contrat (`code_invalide`, `code_expire`, `aucun_code`, `api_indisponible`, `requete_invalide`)
    /// et echecs de transport ou de lecture.
    enum Failure: Error, Equatable {
        case invalidCode, expiredCode, noPendingCode, apiUnavailable, invalidRequest
        case unexpectedResponse
        case unreachable, timedOut
        case verification(String)

        var message: String {
            switch self {
            case .invalidCode: "Code d'appairage incorrect. Relance « hermes pocket-link pair » sur le Mac et réessaie."
            case .expiredCode: "Le code a expiré : relance « hermes pocket-link pair » sur le Mac."
            case .noPendingCode: "Aucun appairage en attente sur le Mac : lance « hermes pocket-link pair » puis scanne le nouveau QR code."
            case .apiUnavailable: "Le serveur API de Hermes n'est pas activé sur le Mac (clé API introuvable). Active-le puis relance « hermes pocket-link pair »."
            case .invalidRequest: "Le Mac n'a pas compris la demande d'appairage. Mets à jour l'app et le plugin pocket-link."
            case .unexpectedResponse: "Réponse inattendue du Mac pendant l'appairage."
            case .unreachable: "Impossible de joindre le Mac. Vérifie qu'il est allumé, que la gateway Hermes tourne et que le plugin pocket-link est actif."
            case .timedOut: "Le Mac n'a pas répondu à temps. Vérifie qu'il est allumé et que la gateway Hermes tourne, puis réessaie."
            case let .verification(detail): "Appairé, mais la vérification de la connexion a échoué : \(detail)"
            }
        }
    }

    static func decodeResponse(_ data: Data) -> Result<Grant, Failure> {
        guard data.count <= maxResponseBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let ok = object["ok"] as? Bool
        else { return .failure(.unexpectedResponse) }
        guard ok else {
            switch object["error"] as? String {
            case "code_invalide": return .failure(.invalidCode)
            case "code_expire": return .failure(.expiredCode)
            case "aucun_code": return .failure(.noPendingCode)
            case "api_indisponible": return .failure(.apiUnavailable)
            case "requete_invalide": return .failure(.invalidRequest)
            default: return .failure(.unexpectedResponse)
            }
        }
        guard object["v"] as? Int == 1, let key = object["api_key"] as? String, !key.isEmpty
        else { return .failure(.unexpectedResponse) }
        let token = (object["mgmt_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return .success(Grant(apiKey: key, mgmtToken: token, macName: (object["mac_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
    }
}
