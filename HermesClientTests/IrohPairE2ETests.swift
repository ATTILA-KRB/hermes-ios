import XCTest
@testable import HermesClient

/// Bout en bout, ignore par defaut. Lancer avec (variables passees par `TEST_RUNNER_`) :
///   HERMES_IROH_E2E_PAIR_LINK=<hermes://pair?…>  appairage reel puis `/health` 200 via l'adresse enregistree ;
///   HERMES_IROH_E2E_MGMT_ID=<id du Mac>          `GET /api/health` de gestion par le port 8443 (ALPN `hermes-mgmt/1`).
/// L'appairage ecrit dans le Trousseau du simulateur : il est restaure a la fin.
final class IrohPairE2ETests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private func value(_ name: String) throws -> String {
        try XCTUnwrap(env[name].flatMap { $0.isEmpty ? nil : $0 }, "\(name) absent")
    }

    func testPairThenHealthThroughRegisteredAddress() async throws {
        try XCTSkipUnless(env["HERMES_IROH_E2E_PAIR_LINK"]?.isEmpty == false, "E2E appairage desactive")
        let raw = try value("HERMES_IROH_E2E_PAIR_LINK")
        let suite = "hermes-pair-e2e-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousKey = KeychainStore.read(account: AppSettings.apiKeyAccount)
        let previousToken = KeychainStore.read(account: AppSettings.mgmtTokenAccount)
        defer {
            defaults.removePersistentDomain(forName: suite)
            if let previousKey { try? KeychainStore.save(previousKey, account: AppSettings.apiKeyAccount) } else { KeychainStore.delete(account: AppSettings.apiKeyAccount) }
            if let previousToken { try? KeychainStore.save(previousToken, account: AppSettings.mgmtTokenAccount) } else { KeychainStore.delete(account: AppSettings.mgmtTokenAccount) }
        }
        let link = try PairingLink.parse(raw).get()
        let grant = try await PairingService.pair(link: link, deviceName: "iPhone E2E", defaults: defaults)
        print("IROH-E2E appairage: mac_name=\(grant.macName ?? "-") jeton_gestion=\(grant.mgmtToken != nil)")
        let address = try XCTUnwrap(defaults.string(forKey: AppSettings.baseURLKey))
        XCTAssertEqual(address, link.address)
        let (_, response) = try await HermesAPIClient.makeSession().data(from: XCTUnwrap(URL(string: address + "/health")))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        // La cle recue ouvre l'API (v1/models) : preuve qu'elle est la bonne.
        let configuration = try AppSettings.configuration(defaults: defaults)
        let models = try await HermesAPIClient().listModels(configuration: configuration)
        print("IROH-E2E modeles:", models.count)
        // Jeton de gestion recu : il ouvre la gestion par le port 8443 (ALPN `hermes-mgmt/1`).
        if let token = grant.mgmtToken {
            XCTAssertTrue(ManagementTokenFormat.isValid(token), "format du jeton de gestion")
            let management = try XCTUnwrap(ManagementConfiguration(gatewayURL: XCTUnwrap(URL(string: address)), token: token))
            let available = await HermesManagementClient().isAvailable(management)
            print("IROH-E2E gestion disponible:", available)
            XCTAssertTrue(available)
        }
    }

    func testManagementHealthThroughPort8443() async throws {
        try XCTSkipUnless(env["HERMES_IROH_E2E_MGMT_ID"]?.isEmpty == false, "E2E gestion desactive")
        let id = try value("HERMES_IROH_E2E_MGMT_ID")
        let url = try XCTUnwrap(URL(string: "hermes-iroh://\(id):8443/api/health"))
        let (data, response) = try await HermesAPIClient.makeSession().data(from: url)
        print("IROH-E2E gestion:", (response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data.prefix(600), as: UTF8.self))
        // Sans jeton, le vrai proxy repond 401 : l'important est qu'une reponse HTTP revienne par ce canal.
        XCTAssertTrue([200, 401].contains((response as? HTTPURLResponse)?.statusCode ?? 0))
    }
}
