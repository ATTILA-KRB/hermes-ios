import Security
import XCTest
@testable import HermesClient

/// Validation de l'Adresse, contrat du jeton hmc_ (partage avec le proxy) et journal de migration Keychain.
/// Placeholder unique : mon-mac.tailnet.ts.net (aucun vrai nom de tailnet, UDID ni jeton).
final class AddressTokenTests: XCTestCase {
    private let host = "mon-mac.tailnet.ts.net"
    private let ok = "https://mon-mac.tailnet.ts.net"

    private func v(_ s: String, local: Bool = false) -> ServerAddressValidator.Result {
        ServerAddressValidator.validate(s, allowLocal: local)
    }

    // MARK: Adresse

    func testAcceptsAndNormalizes() {
        XCTAssertEqual(v(host), .ok(normalized: ok))
        XCTAssertEqual(v("  \(host)\n"), .ok(normalized: ok))
        XCTAssertEqual(v("HTTPS://MON-MAC.Tailnet.TS.NET"), .ok(normalized: ok))
        XCTAssertEqual(v("https://\(host)."), .ok(normalized: ok))
        XCTAssertEqual(v("https://xn--mon-mac-9ya.tailnet.ts.net"), .ok(normalized: "https://xn--mon-mac-9ya.tailnet.ts.net"))
    }

    func testWarnsWhenNotTailscale() {
        XCTAssertEqual(v("mon-mac.example.com"), .warning(normalized: "https://mon-mac.example.com", .notTailscale))
        XCTAssertNotNil(v("mon-mac.example.com").normalized)
    }

    func testRefusals() {
        let cases: [(String, ServerAddressValidator.Refusal)] = [
            ("", .empty), ("   ", .empty),
            ("https://\(host):8443", .port), ("\(host):8443", .port),
            ("https://\(host)/", .path), ("https://\(host)/v1", .path),
            ("https://\(host)?a=b", .query), ("https://\(host)#x", .fragment),
            ("https://alice@\(host)", .userInfo),
            ("http://\(host)", .scheme), ("ftp://\(host)", .scheme),
            ("https://192.168.1.10", .ipv4), ("100.64.0.1", .ipv4), ("127.1", .ipv4), ("2130706433", .ipv4), ("0x7f.0.0.1", .ipv4),
            ("https://[fd7a:115c::1]", .ipv6), ("[::1]", .ipv6),
            ("mon-mac", .shortName),
            ("https://mon-mac.tailnet.ts.net.é", .notASCII), ("mön-mac.tailnet.ts.net", .notASCII),
            ("mon mac.tailnet.ts.net", .malformed), ("-mon.tailnet.ts.net", .malformed), ("a..ts.net", .malformed),
            ("localhost", .local), ("127.0.0.1", .local),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(v(input), .refused(expected), "refus attendu pour la categorie \(expected)")
        }
    }

    func testHttpIsNeverRewritten() {
        XCTAssertNil(v("http://\(host)").normalized)
    }

    func testLocalOnlyWhenFlagInjected() {
        XCTAssertEqual(v("localhost", local: true), .ok(normalized: "https://localhost"))
        XCTAssertEqual(v("127.0.0.1", local: true), .ok(normalized: "https://127.0.0.1"))
        XCTAssertEqual(v("localhost", local: false), .refused(.local))
        #if !DEBUG
        XCTAssertFalse(ServerAddressValidator.allowsLocalByDefault)
        #endif
    }

    func testRefusalMessagesAreFixedAndNeverEchoTheInput() {
        let secret = "zz-secret-zz"
        for input in ["https://\(secret).ts.net:99", "https://\(secret).ts.net/p", "http://\(secret).ts.net", "user@\(secret).ts.net", "\(secret)é.ts.net"] {
            guard case let .refused(reason) = v(input) else { XCTFail("refus attendu"); continue }
            XCTAssertFalse(reason.message.contains(secret))
            XCTAssertFalse(HermesError.addressRefused(reason).errorDescription?.contains(secret) ?? true)
        }
        XCTAssertEqual(Set(ServerAddressValidator.Refusal.allCases.map(\.message)).count, ServerAddressValidator.Refusal.allCases.count)
    }

    // MARK: Tester la connexion

    func testTestConnectionWithRefusedAddressSendsNoRequest() async {
        CountingStub.count = 0
        let defaults = UserDefaults(suiteName: "addr-test-\(UUID().uuidString)")!
        let client = HermesAPIClient(session: CountingStub.session())
        for bad in ["http://\(host)", "https://\(host):8642", "https://\(host)/v1", "192.168.1.10", "mon-mac"] {
            do {
                _ = try await AppSettings.testAndSave(baseURL: bad, apiKey: "k", model: "m", defaults: defaults, client: client, allowLocal: false)
                XCTFail("refus attendu")
            } catch {
                guard case HermesError.addressRefused = error else { XCTFail("mauvaise erreur : \(error)"); continue }
            }
        }
        XCTAssertEqual(CountingStub.count, 0, "aucune requete ne doit partir")
        XCTAssertNil(defaults.string(forKey: AppSettings.baseURLKey))
    }

    func testTestConnectionWithValidAddressSendsRequestAndStoresNormalized() async throws {
        CountingStub.count = 0
        let apiAccount = AppSettings.apiKeyAccount
        let saved = KeychainStore.read(account: apiAccount)
        addTeardownBlock { if let saved { try? KeychainStore.save(saved, account: apiAccount) } else { KeychainStore.delete(account: apiAccount) } }
        let defaults = UserDefaults(suiteName: "addr-test-\(UUID().uuidString)")!
        let models = try await AppSettings.testAndSave(baseURL: " HTTPS://MON-MAC.tailnet.ts.net. ", apiKey: "k", model: "m",
                                                       defaults: defaults, client: HermesAPIClient(session: CountingStub.session()), allowLocal: false)
        XCTAssertEqual(models, ["m1"])
        XCTAssertEqual(CountingStub.count, 1)
        XCTAssertEqual(defaults.string(forKey: AppSettings.baseURLKey), ok)
    }

    // MARK: Jeton : contrat partage

    private final class BundleToken {}
    /// Fichiers de `contracts/` copies dans le bundle de tests (voir project.yml).
    private static func contractFile(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: BundleToken.self).url(forResource: name, withExtension: nil), "\(name) absent du bundle de tests")
    }

    private func contract() throws -> String {
        let text = try String(contentsOf: try Self.contractFile("hmc-token.regex"), encoding: .utf8)
        XCTAssertFalse(text.contains("\n"), "une ligne, sans saut de ligne final")
        XCTAssertFalse(text.hasPrefix("^") || text.hasPrefix("\\A") || text.hasSuffix("$") || text.hasSuffix("\\Z"), "corps sans ancres")
        return text
    }

    func testSwiftPatternEqualsContract() throws {
        XCTAssertEqual(ManagementTokenFormat.pattern, try contract())
    }

    func testSharedCasesOnRawValidator() throws {
        let data = try Data(contentsOf: try Self.contractFile("hmc-token.cases.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let valid = try XCTUnwrap(json["valid"] as? [String]), invalid = try XCTUnwrap(json["invalid"] as? [String])
        XCTAssertFalse(valid.isEmpty); XCTAssertFalse(invalid.isEmpty)
        for s in valid { XCTAssertTrue(ManagementTokenFormat.isValid(s), "doit etre valide : \(s)") }
        for s in invalid { XCTAssertFalse(ManagementTokenFormat.isValid(s), "doit etre rejete : \(s.debugDescription)") }
        // « valide + \n » rejete, brut.
        XCTAssertFalse(ManagementTokenFormat.isValid(valid[0] + "\n"))
    }

    // MARK: Jeton : nettoyage et ecriture

    func testSanitizeOnlyStripsWhitespace() {
        let token = "hmc_0123abcd_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        XCTAssertEqual(ManagementTokenFormat.sanitized("  \(token)\n"), token)
        XCTAssertEqual(ManagementTokenFormat.sanitized("hmc_0123abcd_\nAAAAAAAAAAAA AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\r\n"), token)
        XCTAssertEqual(ManagementTokenFormat.sanitized("Bearer\(token)"), "Bearer" + token, "pas de reparation au-dela des espaces")
        XCTAssertTrue(ManagementTokenFormat.isValid(ManagementTokenFormat.sanitized(" \(token) \n")))
    }

    func testInvalidTokenWritesNothingAndKeepsOldOne() throws {
        let account = AppSettings.mgmtTokenAccount
        let saved = KeychainStore.read(account: account)
        addTeardownBlock { if let saved { try? KeychainStore.save(saved, account: account) } else { KeychainStore.delete(account: account) } }
        let old = "hmc_0123abcd_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        try AppSettings.saveMgmtToken(" \(old)\n")
        XCTAssertEqual(KeychainStore.read(account: account), old)
        var calls = 0
        let (add, update) = (KeychainStore.itemAdd, KeychainStore.itemUpdate)
        addTeardownBlock { KeychainStore.itemAdd = add; KeychainStore.itemUpdate = update }
        KeychainStore.itemAdd = { calls += 1; return add($0) }
        KeychainStore.itemUpdate = { calls += 1; return update($0, $1) }
        XCTAssertThrowsError(try AppSettings.saveMgmtToken("pas-un-jeton")) {
            XCTAssertEqual($0 as? ManagementTokenError, .invalidFormat)
        }
        XCTAssertEqual(calls, 0, "rien n'est ecrit")
        XCTAssertEqual(KeychainStore.read(account: account), old, "l'ancien jeton est conserve")
        XCTAssertFalse(ManagementTokenFormat.invalidMessage.contains("pas-un-jeton"))
    }

    // MARK: Journal de migration

    func testMigrationLogsContainNoSensitiveData() {
        let suite = "mig-log-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        let botAccount = AppSettings.apiKeyAccount(for: "zzprofilsecret")
        let accounts = [AppSettings.mgmtTokenAccount, botAccount]
        let saved = accounts.map { KeychainStore.read(account: $0) }
        addTeardownBlock {
            KeychainMigration.logSink = nil
            for (a, v) in zip(accounts, saved) { if let v { try? KeychainStore.save(v, account: a) } else { KeychainStore.delete(account: a) } }
        }
        XCTAssertNoThrow(try KeychainStore.save("hmc_valeur-secrete", account: AppSettings.mgmtTokenAccount,
                                                accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly))
        XCTAssertNoThrow(try KeychainStore.save("cle-secrete", account: botAccount,
                                                accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly))
        var lines: [String] = []
        KeychainMigration.logSink = { lines.append($0) }
        _ = KeychainMigration.run(defaults: d, bots: [Bot(profile: "zzprofilsecret", name: "T")], protectedDataAvailable: true)
        _ = KeychainMigration.run(defaults: d, bots: [], protectedDataAvailable: true)
        _ = KeychainMigration.run(defaults: UserDefaults(suiteName: suite + "b")!, bots: [], protectedDataAvailable: false)
        let all = lines.joined(separator: "\n")
        XCTAssertTrue(all.contains("jeton gestion, classe AfterFirstUnlockThisDeviceOnly -> WhenUnlockedThisDeviceOnly"), all)
        XCTAssertTrue(all.contains("clé de bot, classe WhenUnlockedThisDeviceOnly -> AfterFirstUnlockThisDeviceOnly"), all)
        XCTAssertTrue(all.contains("version lue 0, version cible \(KeychainMigration.currentVersion), résultat effectuée"), all)
        XCTAssertTrue(all.contains("résultat déjà à jour"), all)
        XCTAssertTrue(all.contains("résultat reportée"), all)
        for forbidden in ["valeur-secrete", "cle-secrete", "zzprofilsecret", "com.attilakrb", AppSettings.mgmtTokenAccount, "hermes.apiKey"] {
            XCTAssertFalse(all.contains(forbidden), "fuite : \(forbidden)")
        }
        XCTAssertEqual(KeychainMigration.categoryLabel(account: AppSettings.apiKeyAccount), "clé API")
    }
}

/// Faux serveur : compte les requetes recues.
final class CountingStub: URLProtocol {
    nonisolated(unsafe) static var count = 0
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingStub.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.count += 1
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"m1"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
