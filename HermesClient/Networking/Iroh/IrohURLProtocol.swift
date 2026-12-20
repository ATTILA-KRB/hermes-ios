import Foundation
import IrohLib

/// `URLProtocol` du schema `hermes-iroh://<EndpointId>/chemin` : la requete HTTP part brute dans un flux QUIC iroh
/// (contrat de fil `hermes-api/1`), la reponse est livree au fil de l'eau (SSE compris).
final class IrohURLProtocol: URLProtocol, @unchecked Sendable {
    /// Plafond du corps de requete lu en memoire (JSON + pieces jointes en base64).
    static let maxBodyBytes = 64 * 1024 * 1024

    private let lock = NSLock()
    private var loader: Task<Void, Never>?
    private var stopped = false
    // Ne pas nommer `task` : collision avec `URLProtocol.task`.

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme?.lowercased() == IrohAddress.scheme
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let loader = Task { [weak self] in
            do {
                try await self?.perform(request)
                self?.deliver { $0.urlProtocolDidFinishLoading($1) }
            } catch {
                self?.deliver { $0.urlProtocol($1, didFailWithError: IrohTransportError.urlError(from: error)) }
            }
        }
        lock.withLock { self.loader = loader }
    }

    override func stopLoading() {
        let loader = lock.withLock { () -> Task<Void, Never>? in
            stopped = true
            return self.loader
        }
        loader?.cancel()
    }

    /// Appelle le client sauf si `stopLoading` est deja passe (le client n'est alors plus valide).
    private func deliver(_ call: (URLProtocolClient, URLProtocol) -> Void) {
        guard let client, !lock.withLock({ stopped }) else { return }
        call(client, self)
    }

    // MARK: - Requete

    private func perform(_ request: URLRequest) async throws {
        guard let url = request.url, let id = IrohAddress.endpointID(of: url) else { throw URLError(.badURL) }
        let body = try Self.readBody(of: request)
        let headers = (request.allHTTPHeaderFields ?? [:]).map { (name: $0.key, value: $0.value) }
        let head = try HTTPRequestSerializer.head(method: request.httpMethod ?? "GET", url: url, headers: headers,
                                                  bodyLength: body?.count)
        let timeout = request.timeoutInterval > 0 ? request.timeoutInterval : 60
        // Port de l'URL -> ALPN : aucun = API, 8443 = gestion ; tout autre port est une erreur d'adresse.
        guard let proto = IrohTransport.Channel.forPort(url.port) else { throw URLError(.badURL) }

        let stream = try await Self.cancellable(timeout: timeout) { try await IrohTransport.shared.openStream(to: id, proto: proto) }
        let send = stream.send()
        let recv = stream.recv()
        var finished = false
        defer { if !finished { Self.abort(send: send, recv: recv) } }

        do {
            try await Self.cancellable(timeout: timeout) {
                try await send.writeAll(buf: head + (body ?? Data()))
                try await send.finish()
            }
        } catch let error as IrohError {
            throw await IrohTransport.shared.classify(error, id: id, proto: proto)
        }

        var parser = HTTPResponseParser(isHeadRequest: request.httpMethod?.uppercased() == "HEAD")
        while !parser.isComplete {
            let chunk: Data
            do {
                chunk = try await Self.cancellable(timeout: timeout) { try await recv.read(sizeLimit: 65536) }
            } catch let error as IrohError {
                throw await IrohTransport.shared.classify(error, id: id, proto: proto)
            }
            let events = chunk.isEmpty ? try parser.finish() : try parser.feed(chunk)
            for event in events {
                switch event {
                case let .head(head): deliver { $0.urlProtocol($1, didReceive: Self.response(for: url, head: head),
                                                              cacheStoragePolicy: .notAllowed) }
                case let .body(data): deliver { $0.urlProtocol($1, didLoad: data) }
                case .end: break
                }
            }
        }
        finished = true
    }

    /// Corps de la requete : `httpBodyStream` (dans un URLProtocol, `httpBody` est le plus souvent nil).
    private static func readBody(of request: URLRequest) throws -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotOpenFile) }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maxBodyBytes { throw URLError(.dataLengthExceedsMaximum) }
        }
    }

    /// `Transfer-Encoding` est consomme par l'analyseur : il ne doit pas apparaitre dans la reponse livree.
    private static func response(for url: URL, head: HTTPResponseParser.Head) -> HTTPURLResponse {
        var fields: [String: String] = [:]
        var keys: [String: String] = [:] // minuscule -> casse de la premiere occurrence
        for (name, value) in head.headers where name.lowercased() != "transfer-encoding" {
            if let key = keys[name.lowercased()] {
                fields[key] = (fields[key] ?? "") + ", " + value
            } else {
                keys[name.lowercased()] = name
                fields[name] = value
            }
        }
        return HTTPURLResponse(url: url, statusCode: head.status, httpVersion: "HTTP/1.1", headerFields: fields)
            ?? HTTPURLResponse()
    }

    /// Ferme le flux. Une lecture en attente tient le verrou du flux cote iroh : `stop` attend donc sa fin,
    /// on le lance a part ; `reset` (cote envoi) previent le Mac tout de suite.
    private static func abort(send: SendStream, recv: RecvStream) {
        Task.detached {
            try? await send.reset(errorCode: 0)
            try? await recv.stop(errorCode: 0)
        }
    }

    // MARK: - Delai et annulation

    /// Rend la main des que `operation` finit, que le delai expire (`URLError.timedOut`) ou que la tache est annulee.
    /// Les appels iroh ne sont pas annulables : `operation` peut continuer en arriere-plan, son resultat est ignore.
    static func cancellable<T: Sendable>(timeout: TimeInterval,
                                         _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                gate.install(continuation)
                Task {
                    do { gate.finish(.success(try await operation())) } catch { gate.finish(.failure(error)) }
                }
                Task {
                    try? await Task.sleep(for: .seconds(timeout))
                    gate.finish(.failure(IrohTransportError.Timeout()))
                }
            }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
        }
    }

    /// Reprise unique d'une continuation (la premiere des trois sources gagne).
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var early: Result<T, Error>?
        private var done = false

        func install(_ continuation: CheckedContinuation<T, Error>) {
            let pending = lock.withLock { () -> Result<T, Error>? in
                if let early { return early }
                self.continuation = continuation
                return nil
            }
            if let pending { continuation.resume(with: pending) }
        }

        func finish(_ result: Result<T, Error>) {
            let continuation = lock.withLock { () -> CheckedContinuation<T, Error>? in
                guard !done else { return nil }
                done = true
                if self.continuation == nil { early = result }
                defer { self.continuation = nil }
                return self.continuation
            }
            continuation?.resume(with: result)
        }
    }
}
