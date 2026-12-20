import Foundation
import IrohLib
import UIKit

/// Un echange d'appairage : envoie `request`, rend la reponse brute. Remplacable en test.
protocol PairingTransport: Sendable {
    func exchange(mac: String, request: Data) async throws -> Data
}

/// Transport reel : un flux de l'ALPN `hermes-pair/1`, requete envoyee puis flux termine, reponse lue jusqu'a la fin (16 Kio au plus).
struct IrohPairingTransport: PairingTransport {
    func exchange(mac: String, request: Data) async throws -> Data {
        let timeout = PairingProtocol.timeout
        do {
            return try await IrohURLProtocol.cancellable(timeout: timeout) {
                let stream = try await IrohTransport.shared.openStream(to: mac, proto: .pair)
                let send = stream.send(), recv = stream.recv()
                try await send.writeAll(buf: request)
                try await send.finish()
                var response = Data()
                while true {
                    let chunk = try await recv.read(sizeLimit: 4096)
                    if chunk.isEmpty { return response }
                    response.append(chunk)
                    if response.count > PairingProtocol.maxResponseBytes { throw PairingProtocol.Failure.unexpectedResponse }
                }
            }
        } catch let failure as PairingProtocol.Failure {
            throw failure
        } catch is IrohTransportError.Timeout {
            throw PairingProtocol.Failure.timedOut
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairingProtocol.Failure.unreachable
        }
    }
}

/// Appairage complet : echange, enregistrement par les fonctions existantes des reglages, verification `GET /health`.
enum PairingService {
    /// Verifie la connexion via l'adresse enregistree ; lance si `/health` ne repond pas 200.
    typealias Verifier = @Sendable (_ address: URL) async throws -> Void

    static func pair(link: PairingLink, deviceName: String,
                     transport: PairingTransport = IrohPairingTransport(),
                     defaults: UserDefaults = .standard,
                     verify: Verifier = PairingService.verifyHealth) async throws -> PairingProtocol.Grant {
        let request = PairingProtocol.encodeRequest(code: link.code, deviceName: deviceName)
        let data = try await transport.exchange(mac: link.mac, request: request)
        let grant = try PairingProtocol.decodeResponse(data).get()

        // Le code est consomme cote Mac : tout est enregistre d'un bloc, sans attendre la verification.
        try AppSettings.saveAPIKey(grant.apiKey)
        if let token = grant.mgmtToken, ManagementTokenFormat.isValid(token) {
            try AppSettings.saveMgmtToken(token)
        } else {
            // Nouveau Mac sans gestion (ou jeton au format inattendu) : l'ancien jeton ne lui servirait a rien.
            AppSettings.clearMgmtToken()
        }
        defaults.set(link.address, forKey: AppSettings.baseURLKey)

        guard let url = URL(string: link.address + "/health") else { throw PairingProtocol.Failure.unexpectedResponse }
        do {
            try await verify(url)
        } catch {
            throw PairingProtocol.Failure.verification(HermesError.describe(error))
        }
        return grant
    }

    static let verifyHealth: Verifier = { url in
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (_, response) = try await HermesAPIClient.makeSession().data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw HermesError.http(status: status, message: "") }
    }

    @MainActor static var deviceName: String { UIDevice.current.name }
}
