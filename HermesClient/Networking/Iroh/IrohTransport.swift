import Foundation
import IrohLib

/// Endpoint iroh de l'appareil et connexions vers les Mac. Une connexion par Mac, reutilisee par toutes
/// les requetes (un flux QUIC par requete), recreee quand elle est morte.
actor IrohTransport {
    static let shared = IrohTransport()
    /// ALPN du contrat de fil. `api` et `mgmt` : un flux = une requete HTTP/1.1 brute ; `pair` : un echange JSON.
    enum Channel: String, Sendable {
        case api = "hermes-api/1"
        case mgmt = "hermes-mgmt/1"
        case pair = "hermes-pair/1"

        var alpn: Data { Data(rawValue.utf8) }

        /// Port de l'URL `hermes-iroh://<id>[:port]/…` -> ALPN : aucun port = API, 8443 = gestion, autre = refus (`nil`).
        static func forPort(_ port: Int?) -> Channel? {
            switch port {
            case nil: .api
            case ManagementConfiguration.port?: .mgmt
            default: nil
            }
        }
    }

    /// Une connexion par couple (Mac, ALPN).
    private struct Route: Hashable {
        let id: String
        let proto: Channel
    }

    private var endpoint: Endpoint?
    private var connections: [Route: Connection] = [:]
    private var connecting: [Route: Task<Connection, Error>] = [:]

    /// Identifiant public de cet appareil (a autoriser cote Mac). Cree la cle au premier appel.
    static func deviceEndpointID() throws -> String {
        let key = try SecretKey.fromBytes(bytes: IrohDeviceKey.loadOrCreate())
        return key.public().description
    }

    /// Ouvre un flux vers le Mac `id` (64 hex). Si la connexion existante est morte ou si l'ouverture echoue,
    /// retente UNE fois sur une connexion neuve : aucun octet n'est encore parti a ce stade, le rejeu est sur.
    func openStream(to id: String, proto: Channel = .api) async throws -> BiStream {
        let id = Route(id: id, proto: proto)
        do {
            let connection = try await connection(to: id)
            return try await connection.openBi()
        } catch {
            if let refusal = refusal(from: error) { drop(id); throw refusal }
            drop(id)
        }
        do {
            let connection = try await connection(to: id)
            return try await connection.openBi()
        } catch {
            drop(id)
            throw refusal(from: error) ?? IrohTransportError.urlError(from: error)
        }
    }

    private func connection(to id: Route) async throws -> Connection {
        if let existing = connections[id] {
            if existing.closeReason() == nil { return existing }
            connections[id] = nil
        }
        if let task = connecting[id] { return try await task.value }
        let task = Task { try await self.connect(to: id) }
        connecting[id] = task
        defer { connecting[id] = nil }
        let connection = try await task.value
        connections[id] = connection
        return connection
    }

    private func connect(to route: Route) async throws -> Connection {
        let endpoint = try await ensureEndpoint()
        let address = EndpointAddr(id: try EndpointId.fromString(s: route.id), relayUrl: nil, addresses: [])
        return try await endpoint.connect(addr: address, alpn: route.proto.alpn)
    }

    private func ensureEndpoint() async throws -> Endpoint {
        if let endpoint { return endpoint }
        let key = try IrohDeviceKey.loadOrCreate()
        let created = try await Endpoint.bind(options: EndpointOptions(preset: presetN0(), secretKey: key))
        endpoint = created
        return created
    }

    /// Pour les tests : ferme la connexion SANS l'oublier, comme une coupure reseau que l'app n'a pas encore vue.
    func simulateConnectionLoss(to id: String, proto: Channel = .api) {
        try? connections[Route(id: id, proto: proto)]?.close(errorCode: 0, reason: Data())
    }

    private func drop(_ id: Route) {
        if let connection = connections.removeValue(forKey: id) {
            try? connection.close(errorCode: 0, reason: Data())
        }
    }

    /// Apres un echec de lecture/ecriture sur un flux : la connexion est-elle morte, et pourquoi ? Une connexion morte est
    /// oubliee (la requete suivante en ouvre une neuve) ; un refus 403 du Mac devient `notPaired`.
    func classify(_ error: Error, id: String, proto: Channel = .api) -> Error {
        let id = Route(id: id, proto: proto)
        let reason = connections[id]?.closeReason()
        if let refusal = refusal(from: error) ?? reason.flatMap({ refusal(fromText: $0) }) {
            drop(id)
            return refusal
        }
        if reason != nil { drop(id) }
        return IrohTransportError.urlError(from: error)
    }

    /// Le Mac a-t-il refuse l'appareil (fermeture 403, `non appaire`) ?
    private func refusal(from error: Error) -> Error? {
        let text = Self.describe(error).lowercased()
        return refusal(fromText: text)
    }

    private func refusal(fromText text: String) -> Error? {
        let text = text.lowercased()
        // Formes observees : `ApplicationClose { error_code: 403, reason: b"non appaire" }` et `closed by peer: non appaire (code 403)`.
        let refused = text.contains("non appaire") || text.contains("error_code: 403") || text.contains("(code 403)")
        return refused ? IrohTransportError.notPaired() : nil
    }

    private static func describe(_ error: Error) -> String {
        if let iroh = error as? IrohError { return iroh.message() + " " + iroh.debugDescription }
        return String(describing: error)
    }
}
