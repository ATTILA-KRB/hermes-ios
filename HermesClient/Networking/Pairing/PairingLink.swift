import Foundation

/// Lien d'appairage `hermes://pair?v=1&mac=<64 hexa>&code=<32 hexa>` (contenu du QR affiche par le Mac).
/// PUR : aucun reseau. Les parametres en double sont refuses, les parametres inconnus ignores.
struct PairingLink: Equatable {
    /// EndpointId du Mac, en minuscules.
    let mac: String
    /// Code a usage unique, en minuscules.
    let code: String

    enum Failure: Error, Equatable, CaseIterable {
        case notAPairingLink, version, macID, code, duplicate

        var message: String {
            switch self {
            case .notAPairingLink: "Ce n'est pas un lien d'appairage Hermes. Il commence par hermes://pair et s'affiche avec « hermes pocket-link pair » sur le Mac."
            case .version: "Ce lien vient d'une autre version de Hermes. Mets à jour l'app et le plugin pocket-link."
            case .macID: "L'identifiant du Mac dans ce lien est invalide. Relance « hermes pocket-link pair » sur le Mac."
            case .code: "Le code d'appairage de ce lien est invalide. Relance « hermes pocket-link pair » sur le Mac."
            case .duplicate: "Ce lien d'appairage est mal formé (paramètre répété). Relance « hermes pocket-link pair » sur le Mac."
            }
        }
    }

    static let supportedVersion = "1"

    static func parse(_ raw: String) -> Result<PairingLink, Failure> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == "hermes", components.host?.lowercased() == "pair",
              components.path.isEmpty, components.user == nil, components.port == nil
        else { return .failure(.notAPairingLink) }

        var values: [String: String] = [:]
        for item in components.queryItems ?? [] where ["v", "mac", "code"].contains(item.name) {
            if values[item.name] != nil { return .failure(.duplicate) }
            values[item.name] = item.value ?? ""
        }
        guard values["v"] == supportedVersion else { return .failure(.version) }
        guard let mac = values["mac"], IrohAddress.isEndpointID(mac) else { return .failure(.macID) }
        guard let code = values["code"], isCode(code) else { return .failure(.code) }
        return .success(PairingLink(mac: mac.lowercased(), code: code.lowercased()))
    }

    /// 32 caracteres hexadecimaux (128 bits).
    static func isCode(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66) }
    }

    /// Adresse a enregistrer dans les reglages.
    var address: String { "\(IrohAddress.scheme)://\(mac)" }
}
