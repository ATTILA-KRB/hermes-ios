import Foundation

/// Adresse `hermes-iroh://<EndpointId>` : l'EndpointId du Mac est une cle publique de 32 octets en hexadecimal (64 caracteres).
/// PUR : aucun reseau.
enum IrohAddress {
    static let scheme = "hermes-iroh"

    enum Failure: Error, Equatable {
        case userInfo, port, path, query, fragment, malformedID
    }

    /// Adresse bien formee : `hermes-iroh://` puis 64 caracteres hexadecimaux, rien d'autre. Renvoie la forme normalisee
    /// (schema et identifiant en minuscules). `nil` si `raw` n'est pas une adresse iroh (autre schema).
    static func validate(_ raw: String) -> Result<String, Failure>? {
        let prefix = scheme + "://"
        guard raw.lowercased().hasPrefix(prefix) else { return nil }
        let rest = raw.dropFirst(prefix.count)
        if let i = rest.firstIndex(where: { "/?#@:".contains($0) }) {
            switch rest[i] {
            case "/": return .failure(.path)
            case "?": return .failure(.query)
            case "#": return .failure(.fragment)
            case "@": return .failure(.userInfo)
            default: return .failure(.port)
            }
        }
        guard isEndpointID(String(rest)) else { return .failure(.malformedID) }
        return .success(prefix + rest.lowercased())
    }

    static func isEndpointID(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66) }
    }

    /// EndpointId contenu dans une URL de requete `hermes-iroh://<id>/…`, en minuscules.
    static func endpointID(of url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, let host = url.host, isEndpointID(host) else { return nil }
        return host.lowercased()
    }
}
