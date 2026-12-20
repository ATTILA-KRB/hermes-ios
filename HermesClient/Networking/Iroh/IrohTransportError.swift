import Foundation
import IrohLib

/// Erreurs propres au transport iroh, rendues en `URLError` quand un code standard existe.
enum IrohTransportError {
    static let domain = "HermesIrohTransport"
    private static let notPairedCode = 403

    static let notPairedMessage =
        "Ce Mac ne reconnaît pas cet iPhone. Autorise-le sur le Mac avec « hermes pocket-link allow » et l'identifiant affiché dans les réglages."

    /// Le Mac a ferme la connexion (403, `non appaire`) : l'appareil n'est pas autorise.
    static func notPaired() -> NSError {
        NSError(domain: domain, code: notPairedCode, userInfo: [NSLocalizedDescriptionKey: notPairedMessage])
    }

    static func isNotPaired(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == domain && ns.code == notPairedCode
    }

    /// Delai depasse (marqueur interne, converti en `URLError.timedOut` par `urlError(from:)`).
    struct Timeout: Error {}

    /// Convertit une erreur interne en erreur que le reste de l'app sait lire.
    static func urlError(from error: Error) -> Error {
        switch error {
        case is CancellationError:
            return URLError(.cancelled)
        case is Timeout:
            return URLError(.timedOut)
        case is HTTPResponseParser.ParseError:
            return URLError(.badServerResponse)
        case is HTTPRequestSerializer.SerializeError:
            return URLError(.badURL)
        case let error as URLError:
            return error
        case let error as IrohError:
            // Joignabilite (connexion, relais, delai) ou connexion perdue (le reste).
            switch error.kind() {
            case .connect, .bind, .relay, .timeout, .keyParsing, .invalidInput: return URLError(.cannotConnectToHost)
            default: return URLError(.networkConnectionLost)
            }
        default:
            return error
        }
    }
}
