import CryptoKit
import XCTest
@testable import HermesClient

/// Bout en bout a travers le vrai `URLSession` de l'app, contre le pont de reference (`bridge_ref.py`).
/// Ignore sauf si `HERMES_IROH_E2E_ID` est present :
///   TEST_RUNNER_HERMES_IROH_E2E_ID=<id pont -> API> [TEST_RUNNER_HERMES_IROH_E2E_TEST_ID=<id pont -> serveur de test>]
///   [TEST_RUNNER_HERMES_IROH_E2E_REFUSER_ID=<id pont qui refuse>] xcodebuild test -only-testing:HermesClientTests/IrohE2ETests
final class IrohE2ETests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private func url(_ id: String, _ path: String) -> URL { URL(string: "hermes-iroh://\(id)\(path)")! }

    private func apiID() throws -> String {
        try XCTUnwrap(env["HERMES_IROH_E2E_ID"].flatMap { $0.isEmpty ? nil : $0 }, "HERMES_IROH_E2E_ID absent")
    }

    private func testServerID() throws -> String {
        try XCTUnwrap(env["HERMES_IROH_E2E_TEST_ID"].flatMap { $0.isEmpty ? nil : $0 }, "HERMES_IROH_E2E_TEST_ID absent")
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(env["HERMES_IROH_E2E_ID"]?.isEmpty == false, "E2E iroh desactive (HERMES_IROH_E2E_ID absent)")
    }

    func testHealthReturns200AndJSON() async throws {
        let session = HermesAPIClient.makeSession()
        let (data, response) = try await session.data(for: URLRequest(url: url(apiID(), "/health")))
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertNil(http.value(forHTTPHeaderField: "Transfer-Encoding"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["status"] as? String, "ok")
    }

    func testProtectedRouteWithoutKeyIs401() async throws {
        let session = HermesAPIClient.makeSession()
        let (_, response) = try await session.data(for: URLRequest(url: url(apiID(), "/v1/models")))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 401)
    }

    func testClientAndErrorMessagesGoThroughTheAppClient() async throws {
        // Le vrai client de l'app, sans cle : 401 -> HermesError.unauthorized (statuts d'erreur preserves).
        let base = try XCTUnwrap(HermesAPIClient.normalizedBaseURL("hermes-iroh://\(apiID())"))
        let configuration = HermesConfiguration(baseURL: base, apiKey: "", model: "hermes-agent")
        do {
            _ = try await HermesAPIClient().listModels(configuration: configuration)
            XCTFail("attendu : 401")
        } catch {
            XCTAssertEqual(error as? HermesError, .unauthorized)
        }
    }

    func testTwoSimultaneousRequests() async throws {
        let session = HermesAPIClient.makeSession()
        let id = try apiID()
        async let a = session.data(for: URLRequest(url: url(id, "/health")))
        async let b = session.data(for: URLRequest(url: url(id, "/v1/models")))
        let (ra, rb) = try await (a, b)
        XCTAssertEqual((ra.1 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((rb.1 as? HTTPURLResponse)?.statusCode, 401)
    }

    func testConnectionIsReestablishedAfterLoss() async throws {
        let session = HermesAPIClient.makeSession()
        let id = try apiID()
        _ = try await session.data(for: URLRequest(url: url(id, "/health")))
        await IrohTransport.shared.simulateConnectionLoss(to: id)
        let (_, response) = try await session.data(for: URLRequest(url: url(id, "/health")))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    func testSSEArrivesAsItIsProduced() async throws {
        let session = HermesAPIClient.makeSession()
        let start = Date()
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url(testServerID(), "/sse")))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        var stamps: [TimeInterval] = []
        for try await line in bytes.lines where line.hasPrefix("data:") {
            stamps.append(Date().timeIntervalSince(start))
        }
        print("IROH-E2E SSE instants (s):", stamps.map { String(format: "%.2f", $0) })
        XCTAssertEqual(stamps.count, 5)
        // Le serveur emet toutes les 0,5 s : si tout arrivait d'un bloc a la fin, l'ecart total serait ~0.
        XCTAssertGreaterThan((stamps.last ?? 0) - (stamps.first ?? 0), 1.5)
    }

    func testLargePostBodyKeepsItsIntegrity() async throws {
        let session = HermesAPIClient.makeSession()
        var body = Data(count: 3_000_000)
        body.withUnsafeMutableBytes { buffer in
            for index in buffer.indices { buffer[index] = UInt8(truncatingIfNeeded: index &* 2_654_435_761 >> 7) }
        }
        let expected = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()

        var request = URLRequest(url: url(try testServerID(), "/echo"))
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        // `upload(from:)` fait lire le corps par `httpBodyStream` dans le URLProtocol.
        let (data, response) = try await session.upload(for: request, from: body)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["size"] as? Int, body.count)
        XCTAssertEqual(json["sha256"] as? String, expected)
        XCTAssertEqual(json["ctype"] as? String, "application/octet-stream")

        // Meme corps fourni par `httpBodyStream` explicite.
        var streamed = request
        streamed.httpBodyStream = InputStream(data: body)
        let (data2, _) = try await session.data(for: streamed)
        let json2 = try XCTUnwrap(JSONSerialization.jsonObject(with: data2) as? [String: Any])
        XCTAssertEqual(json2["sha256"] as? String, expected)
    }

    func testLargeDownloadKeepsItsIntegrity() async throws {
        let session = HermesAPIClient.makeSession()
        let (data, _) = try await session.data(for: URLRequest(url: url(testServerID(), "/big")))
        XCTAssertEqual(data.count, 4_000_000)
        let reference = Data((0..<4_000_000).map { UInt8(($0 * 31) % 251) })
        XCTAssertEqual(SHA256.hash(data: data).description, SHA256.hash(data: reference).description)
    }

    func testCancellationReturnsPromptlyAndLeavesTheConnectionUsable() async throws {
        let session = HermesAPIClient.makeSession()
        let id = try testServerID()
        let started = Date()
        let reader = Task { () -> Int in
            let (bytes, _) = try await session.bytes(for: URLRequest(url: url(id, "/slow")))
            var lines = 0
            for try await _ in bytes.lines { lines += 1 }
            return lines
        }
        try await Task.sleep(for: .seconds(2.5))
        reader.cancel()
        let result = await reader.result
        let elapsed = Date().timeIntervalSince(started)
        print("IROH-E2E annulation: retour apres", String(format: "%.2f", elapsed), "s", result)
        XCTAssertLessThan(elapsed, 5)
        if case .success = result { XCTFail("la lecture annulee ne doit pas aller au bout") }

        let (_, response) = try await session.data(for: URLRequest(url: url(id, "/health")))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    func testUnknownDeviceIsReportedAsNotPaired() async throws {
        let refuser = try XCTUnwrap(env["HERMES_IROH_E2E_REFUSER_ID"].flatMap { $0.isEmpty ? nil : $0 },
                                    "HERMES_IROH_E2E_REFUSER_ID absent")
        let session = HermesAPIClient.makeSession()
        // Identifiant public de l'appareil de test : c'est lui qu'on autorise ensuite cote Mac.
        print("IROH-E2E appareil:", (try? IrohTransport.deviceEndpointID()) ?? "?")
        do {
            _ = try await session.data(for: URLRequest(url: url(refuser, "/health")))
            XCTFail("attendu : refus")
        } catch {
            print("IROH-E2E refus:", type(of: error), error)
            XCTAssertTrue(IrohTransportError.isNotPaired(error), "\(error)")
            XCTAssertEqual(HermesError.describe(error), IrohTransportError.notPairedMessage)
        }
    }

    func testUnreachableMacTimesOutOrFailsCleanly() async throws {
        // Identifiant valide mais aucun Mac derriere : erreur reseau claire, pas de blocage.
        let session = HermesAPIClient.makeSession()
        var request = URLRequest(url: url(String(repeating: "0a", count: 32), "/health"))
        request.timeoutInterval = 8
        let started = Date()
        do {
            _ = try await session.data(for: request)
            XCTFail("attendu : echec")
        } catch {
            let code = (error as? URLError)?.code
            print("IROH-E2E injoignable:", code.map { "\($0)" } ?? "\(error)", String(format: "%.1f s", Date().timeIntervalSince(started)))
            XCTAssertTrue([.timedOut, .cannotConnectToHost, .networkConnectionLost].contains(code), "\(error)")
            XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        }
    }
}
