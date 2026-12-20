import XCTest
@testable import HermesClient

final class PairingLinkTests: XCTestCase {
    private let mac = String(repeating: "ab", count: 32)
    private let code = String(repeating: "0f", count: 16)

    private func parse(_ text: String) -> Result<PairingLink, PairingLink.Failure> { PairingLink.parse(text) }

    func testValidLink() {
        XCTAssertEqual(parse("hermes://pair?v=1&mac=\(mac)&code=\(code)"), .success(PairingLink(mac: mac, code: code)))
    }

    func testParameterOrderSurroundingSpacesAndCaseAreTolerated() {
        let upper = mac.uppercased()
        XCTAssertEqual(parse("  HERMES://Pair?code=\(code.uppercased())&mac=\(upper)&v=1\n"),
                       .success(PairingLink(mac: mac, code: code)))
    }

    func testUnknownParametersAreIgnored() {
        XCTAssertEqual(parse("hermes://pair?v=1&mac=\(mac)&code=\(code)&x=1&name=Mac"), .success(PairingLink(mac: mac, code: code)))
    }

    func testAddress() {
        XCTAssertEqual(PairingLink(mac: mac, code: code).address, "hermes-iroh://\(mac)")
    }

    func testRefusals() {
        let table: [(String, PairingLink.Failure)] = [
            ("", .notAPairingLink),
            ("https://pair?v=1&mac=\(mac)&code=\(code)", .notAPairingLink),
            ("hermes://autre?v=1&mac=\(mac)&code=\(code)", .notAPairingLink),
            ("hermes://pair/x?v=1&mac=\(mac)&code=\(code)", .notAPairingLink),
            ("hermes://pair:99?v=1&mac=\(mac)&code=\(code)", .notAPairingLink),
            ("hermes://u@pair?v=1&mac=\(mac)&code=\(code)", .notAPairingLink),
            ("pas un lien", .notAPairingLink),
            ("hermes://pair?mac=\(mac)&code=\(code)", .version),
            ("hermes://pair?v=2&mac=\(mac)&code=\(code)", .version),
            ("hermes://pair?v=&mac=\(mac)&code=\(code)", .version),
            ("hermes://pair?v=1&code=\(code)", .macID),
            ("hermes://pair?v=1&mac=\(String(mac.dropLast()))&code=\(code)", .macID),
            ("hermes://pair?v=1&mac=\(mac)zz&code=\(code)", .macID),
            ("hermes://pair?v=1&mac=\(String(repeating: "g", count: 64))&code=\(code)", .macID),
            ("hermes://pair?v=1&mac=\(mac)", .code),
            ("hermes://pair?v=1&mac=\(mac)&code=", .code),
            ("hermes://pair?v=1&mac=\(mac)&code=\(String(code.dropLast()))", .code),
            ("hermes://pair?v=1&mac=\(mac)&code=\(code)0", .code),
            ("hermes://pair?v=1&mac=\(mac)&code=\(String(repeating: "z", count: 32))", .code),
            ("hermes://pair?v=1&v=1&mac=\(mac)&code=\(code)", .duplicate),
            ("hermes://pair?v=1&mac=\(mac)&mac=\(mac)&code=\(code)", .duplicate),
            ("hermes://pair?v=1&mac=\(mac)&code=\(code)&code=\(code)", .duplicate),
        ]
        for (text, expected) in table {
            XCTAssertEqual(parse(text), .failure(expected), text)
        }
    }

    func testEveryFailureHasAMessageWithoutTailscale() {
        for failure in PairingLink.Failure.allCases {
            XCTAssertFalse(failure.message.isEmpty)
            XCTAssertFalse(failure.message.localizedCaseInsensitiveContains("tailscale"))
        }
    }
}

final class PairingProtocolTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRequestBody() throws {
        let data = PairingProtocol.encodeRequest(code: "ab" + String(repeating: "0", count: 30), deviceName: "iPhone de Test")
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       "{\"code\":\"ab000000000000000000000000000000\",\"name\":\"iPhone de Test\",\"v\":1}")
    }

    func testRequestNameIsTruncatedAndNeverEmpty() throws {
        let long = PairingProtocol.encodeRequest(code: "c", deviceName: String(repeating: "é", count: 100))
        XCTAssertEqual((try json(long)["name"] as? String)?.count, 64)
        XCTAssertEqual(try json(PairingProtocol.encodeRequest(code: "c", deviceName: "  "))["name"] as? String, "iPhone")
        XCTAssertLessThanOrEqual(long.count, 1024)
    }

    func testRequestEscapesQuotes() throws {
        let data = PairingProtocol.encodeRequest(code: "c", deviceName: "L'iPhone \"pro\"")
        XCTAssertEqual(try json(data)["name"] as? String, "L'iPhone \"pro\"")
    }

    func testSuccessResponse() {
        let body = #"{"ok":true,"v":1,"api_key":"sk-test","mgmt_token":"hmc_abcdefgh12345678","mac_name":"Mon Mac"}"#
        XCTAssertEqual(PairingProtocol.decodeResponse(Data(body.utf8)),
                       .success(.init(apiKey: "sk-test", mgmtToken: "hmc_abcdefgh12345678", macName: "Mon Mac")))
    }

    func testSuccessWithoutManagementToken() {
        let body = #"{"ok":true,"v":1,"api_key":"sk-test","mgmt_token":null,"mac_name":"Mac"}"#
        XCTAssertEqual(PairingProtocol.decodeResponse(Data(body.utf8)), .success(.init(apiKey: "sk-test", mgmtToken: nil, macName: "Mac")))
    }

    func testContractErrors() {
        let table: [(String, PairingProtocol.Failure)] = [
            ("code_invalide", .invalidCode), ("code_expire", .expiredCode), ("aucun_code", .noPendingCode),
            ("api_indisponible", .apiUnavailable), ("requete_invalide", .invalidRequest), ("inconnue", .unexpectedResponse),
        ]
        for (error, expected) in table {
            XCTAssertEqual(PairingProtocol.decodeResponse(Data(#"{"ok":false,"error":"\#(error)"}"#.utf8)), .failure(expected), error)
        }
    }

    func testMalformedResponses() {
        for body in ["", "pas du json", "[]", "{}", #"{"ok":true}"#, #"{"ok":true,"v":2,"api_key":"k"}"#,
                     #"{"ok":true,"v":1,"api_key":""}"#, #"{"ok":false}"#] {
            XCTAssertEqual(PairingProtocol.decodeResponse(Data(body.utf8)), .failure(.unexpectedResponse), body)
        }
        let huge = Data(#"{"ok":true,"v":1,"api_key":"k","pad":""#.utf8) + Data(repeating: 0x61, count: 17 * 1024) + Data("\"}".utf8)
        XCTAssertEqual(PairingProtocol.decodeResponse(huge), .failure(.unexpectedResponse))
    }

    func testMessagesAreFrenchAndWithoutTailscaleOrSecrets() {
        XCTAssertEqual(PairingProtocol.Failure.expiredCode.message, "Le code a expiré : relance « hermes pocket-link pair » sur le Mac.")
        let all: [PairingProtocol.Failure] = [.invalidCode, .expiredCode, .noPendingCode, .apiUnavailable, .invalidRequest,
                                              .unexpectedResponse, .unreachable, .timedOut, .verification("x")]
        for failure in all {
            XCTAssertFalse(failure.message.localizedCaseInsensitiveContains("tailscale"), failure.message)
        }
    }
}

final class IrohChannelTests: XCTestCase {
    func testChannelFollowsThePort() {
        XCTAssertEqual(IrohTransport.Channel.forPort(nil), .api)
        XCTAssertEqual(IrohTransport.Channel.forPort(8443), .mgmt)
        for port in [80, 443, 8642, 9122, 0, 1] { XCTAssertNil(IrohTransport.Channel.forPort(port), "\(port)") }
    }

    func testALPNNames() {
        XCTAssertEqual(IrohTransport.Channel.api.rawValue, "hermes-api/1")
        XCTAssertEqual(IrohTransport.Channel.mgmt.rawValue, "hermes-mgmt/1")
        XCTAssertEqual(IrohTransport.Channel.pair.rawValue, "hermes-pair/1")
    }

    func testEnteredAddressStillRefusesAnyPort() {
        let id = String(repeating: "ab", count: 32)
        XCTAssertEqual(IrohAddress.validate("hermes-iroh://\(id):8443"), .failure(.port))
    }

    func testURLPortIsKeptByURLAndHostStaysTheID() throws {
        let id = String(repeating: "ab", count: 32)
        let url = try XCTUnwrap(URL(string: "hermes-iroh://\(id):8443/api/health"))
        XCTAssertEqual(url.port, 8443)
        XCTAssertEqual(IrohAddress.endpointID(of: url), id)
    }

    func testManagementRootForIrohAddress() throws {
        let id = String(repeating: "ab", count: 32)
        let gateway = try XCTUnwrap(URL(string: "hermes-iroh://\(id)"))
        XCTAssertEqual(ManagementConfiguration.root(from: gateway)?.absoluteString, "hermes-iroh://\(id):8443")
        let configuration = try XCTUnwrap(ManagementConfiguration(gatewayURL: gateway, token: "hmc_x"))
        XCTAssertEqual(configuration.root.appendingPathComponent("api/health").absoluteString, "hermes-iroh://\(id):8443/api/health")
    }

    func testManagementRootForHTTPSIsUnchanged() throws {
        let gateway = try XCTUnwrap(URL(string: "https://mon-mac.tailnet.ts.net"))
        XCTAssertEqual(ManagementConfiguration.root(from: gateway)?.absoluteString, "https://mon-mac.tailnet.ts.net:8443")
    }

    func testManagementRequestHeadKeepsFixedHostAndPath() throws {
        let id = String(repeating: "ab", count: 32)
        let url = try XCTUnwrap(URL(string: "hermes-iroh://\(id):8443/api/plugins/kanban/board?board=x"))
        let head = try HTTPRequestSerializer.head(method: "GET", url: url, headers: [("Authorization", "Bearer hmc_x")], bodyLength: nil)
        XCTAssertEqual(String(decoding: head, as: UTF8.self),
                       "GET /api/plugins/kanban/board?board=x HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nAuthorization: Bearer hmc_x\r\n\r\n")
    }

    func testNoIrohErrorTextMentionsTailscale() {
        let errors: [Error] = [URLError(.cannotConnectToHost), URLError(.timedOut), URLError(.notConnectedToInternet),
                               HermesError.invalidBaseURL, HermesError.unauthorized, IrohTransportError.notPaired()]
        for error in errors {
            XCTAssertFalse(HermesError.describe(error).localizedCaseInsensitiveContains("tailscale"), HermesError.describe(error))
        }
        XCTAssertFalse(HermesError.invalidBaseURL.localizedDescription.localizedCaseInsensitiveContains("tailscale"))
    }
}

/// Transport simule : rend une reponse fixe (ou une erreur) et note la requete recue.
private final class FakePairingTransport: PairingTransport, @unchecked Sendable {
    var response: Result<Data, Error>
    private(set) var received: [(mac: String, request: Data)] = []
    init(_ response: Result<Data, Error>) { self.response = response }
    func exchange(mac: String, request: Data) async throws -> Data {
        received.append((mac, request))
        return try response.get()
    }
}

final class PairingServiceTests: XCTestCase {
    private let mac = String(repeating: "cd", count: 32)
    private let code = String(repeating: "1e", count: 16)
    private var defaults: UserDefaults!
    private var suite: String!
    private var savedKey: String?
    private var savedToken: String?

    override func setUp() {
        suite = "hermes-pairing-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        // Les tests ecrivent dans le vrai Trousseau du simulateur : on le restaure apres.
        savedKey = KeychainStore.read(account: AppSettings.apiKeyAccount)
        savedToken = KeychainStore.read(account: AppSettings.mgmtTokenAccount)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        restore(AppSettings.apiKeyAccount, savedKey)
        restore(AppSettings.mgmtTokenAccount, savedToken)
    }

    private func restore(_ account: String, _ value: String?) {
        if let value { try? KeychainStore.save(value, account: account) } else { KeychainStore.delete(account: account) }
    }

    private static let token = "hmc_a1b2c3d4_" + String(repeating: "x", count: 43)
    private var link: PairingLink { PairingLink(mac: mac, code: code) }
    private func ok(_ token: String?) -> Result<Data, Error> {
        let t = token.map { "\"\($0)\"" } ?? "null"
        return .success(Data(#"{"ok":true,"v":1,"api_key":"sk-pairing-test","mgmt_token":\#(t),"mac_name":"Mac de test"}"#.utf8))
    }

    func testSuccessRegistersAddressKeyAndTokenThenVerifiesHealth() async throws {
        let transport = FakePairingTransport(ok(Self.token))
        let verified = Locked<URL?>(nil)
        let grant = try await PairingService.pair(link: link, deviceName: "iPhone test", transport: transport, defaults: defaults,
                                                  verify: { url in verified.set(url) })
        XCTAssertEqual(grant.macName, "Mac de test")
        XCTAssertEqual(transport.received.count, 1)
        XCTAssertEqual(transport.received[0].mac, mac)
        XCTAssertEqual(String(decoding: transport.received[0].request, as: UTF8.self),
                       "{\"code\":\"\(code)\",\"name\":\"iPhone test\",\"v\":1}")
        XCTAssertEqual(defaults.string(forKey: AppSettings.baseURLKey), "hermes-iroh://\(mac)")
        XCTAssertEqual(AppSettings.apiKey, "sk-pairing-test")
        XCTAssertEqual(KeychainStore.read(account: AppSettings.mgmtTokenAccount), Self.token)
        XCTAssertEqual(verified.get()?.absoluteString, "hermes-iroh://\(mac)/health")
        // L'adresse enregistree est acceptee par le validateur et donne la racine de gestion iroh.
        XCTAssertEqual(ServerAddressValidator.validate("hermes-iroh://\(mac)").normalized, "hermes-iroh://\(mac)")
        let management = AppSettings.managementConfiguration(defaults: defaults)
        XCTAssertEqual(management?.root.absoluteString, "hermes-iroh://\(mac):8443")
    }

    func testNullManagementTokenClearsTheOldOne() async throws {
        try AppSettings.saveMgmtToken("hmc_0123abcd_" + String(repeating: "Z", count: 43))
        _ = try await PairingService.pair(link: link, deviceName: "x", transport: FakePairingTransport(ok(nil)),
                                          defaults: defaults, verify: { _ in })
        XCTAssertNil(KeychainStore.read(account: AppSettings.mgmtTokenAccount))
    }

    func testMalformedManagementTokenIsIgnoredNotFatal() async throws {
        _ = try await PairingService.pair(link: link, deviceName: "x", transport: FakePairingTransport(ok("pas-un-jeton")),
                                          defaults: defaults, verify: { _ in })
        XCTAssertNil(KeychainStore.read(account: AppSettings.mgmtTokenAccount))
        XCTAssertEqual(AppSettings.apiKey, "sk-pairing-test")
    }

    func testContractErrorWritesNothing() async throws {
        try AppSettings.saveAPIKey("cle-existante")
        let transport = FakePairingTransport(.success(Data(#"{"ok":false,"error":"code_expire"}"#.utf8)))
        do {
            _ = try await PairingService.pair(link: link, deviceName: "x", transport: transport, defaults: defaults, verify: { _ in })
            XCTFail("attendu : code expire")
        } catch {
            XCTAssertEqual(error as? PairingProtocol.Failure, .expiredCode)
        }
        XCTAssertNil(defaults.string(forKey: AppSettings.baseURLKey))
        XCTAssertEqual(AppSettings.apiKey, "cle-existante")
    }

    func testTransportErrorPropagatesWithoutWriting() async {
        let transport = FakePairingTransport(.failure(PairingProtocol.Failure.unreachable))
        do {
            _ = try await PairingService.pair(link: link, deviceName: "x", transport: transport, defaults: defaults, verify: { _ in })
            XCTFail("attendu : Mac injoignable")
        } catch {
            XCTAssertEqual(error as? PairingProtocol.Failure, .unreachable)
        }
        XCTAssertNil(defaults.string(forKey: AppSettings.baseURLKey))
    }

    func testFailedHealthCheckIsReportedButPairingStaysRegistered() async {
        struct Down: Error {}
        do {
            _ = try await PairingService.pair(link: link, deviceName: "x", transport: FakePairingTransport(ok(nil)),
                                              defaults: defaults, verify: { _ in throw URLError(.cannotConnectToHost) })
            XCTFail("attendu : verification en echec")
        } catch {
            guard case .verification? = error as? PairingProtocol.Failure else { return XCTFail("\(error)") }
        }
        // Le code est consomme cote Mac : les valeurs recues restent enregistrees.
        XCTAssertEqual(defaults.string(forKey: AppSettings.baseURLKey), "hermes-iroh://\(mac)")
    }

    @MainActor func testViewModelStepsAndErrors() async {
        let transport = FakePairingTransport(ok(nil))
        let paired = Locked(false)
        let model = PairingViewModel(start: .pasting, transport: transport, defaults: defaults, deviceName: "iPhone", verify: { _ in },
                                     onPaired: { paired.set(true) })
        await model.submit("n'importe quoi")
        XCTAssertEqual(model.step, .failed(PairingLink.Failure.notAPairingLink.message))
        XCTAssertTrue(transport.received.isEmpty, "un lien invalide n'ouvre aucune connexion")
        await model.submit("hermes://pair?v=1&mac=\(mac)&code=\(code)")
        XCTAssertEqual(model.step, .success(macName: "Mac de test"))
        XCTAssertTrue(paired.get())
        XCTAssertEqual(transport.received.count, 1)
    }
}

/// Valeur partagee entre une fermeture `@Sendable` et le test.
private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func set(_ new: T) { lock.withLock { value = new } }
    func get() -> T { lock.withLock { value } }
}
