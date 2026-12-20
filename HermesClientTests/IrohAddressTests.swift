import XCTest
@testable import HermesClient

final class IrohAddressTests: XCTestCase {
    private let id = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

    func testValidAddressIsAccepted() {
        XCTAssertEqual(ServerAddressValidator.validate("hermes-iroh://\(id)", allowLocal: false),
                       .ok(normalized: "hermes-iroh://\(id)"))
        // Majuscules et espaces autour : normalises.
        XCTAssertEqual(ServerAddressValidator.validate("  HERMES-IROH://\(id.uppercased())\n", allowLocal: false).normalized,
                       "hermes-iroh://\(id)")
    }

    func testMalformedAddressesAreRefused() {
        let cases: [(String, ServerAddressValidator.Refusal)] = [
            ("hermes-iroh://", .irohID),
            ("hermes-iroh://\(id.dropLast())", .irohID),
            ("hermes-iroh://\(id)0", .irohID),
            ("hermes-iroh://" + String(repeating: "g", count: 64), .irohID),
            ("hermes-iroh://\(id):8642", .port),
            ("hermes-iroh://\(id)/", .path),
            ("hermes-iroh://\(id)/v1", .path),
            ("hermes-iroh://\(id)?x=1", .query),
            ("hermes-iroh://\(id)#a", .fragment),
            ("hermes-iroh://nom@\(id)", .userInfo),
        ]
        for (input, refusal) in cases {
            XCTAssertEqual(ServerAddressValidator.validate(input, allowLocal: false).refusal, refusal, input)
        }
    }

    func testHTTPSVerdictsAreUnchanged() {
        XCTAssertEqual(ServerAddressValidator.validate("https://mon-mac.tailnet.ts.net", allowLocal: false),
                       .ok(normalized: "https://mon-mac.tailnet.ts.net"))
        XCTAssertEqual(ServerAddressValidator.validate("http://mon-mac.tailnet.ts.net", allowLocal: false).refusal, .scheme)
        XCTAssertEqual(ServerAddressValidator.validate("ftp://\(id)", allowLocal: false).refusal, .scheme)
        XCTAssertEqual(ServerAddressValidator.validate(id, allowLocal: false).refusal, .shortName)
    }

    func testNormalizedBaseURL() {
        XCTAssertEqual(HermesAPIClient.normalizedBaseURL("hermes-iroh://\(id)")?.absoluteString, "hermes-iroh://\(id)")
        XCTAssertEqual(HermesAPIClient.normalizedBaseURL(" hermes-iroh://\(id.uppercased()) ")?.absoluteString,
                       "hermes-iroh://\(id)")
        XCTAssertNil(HermesAPIClient.normalizedBaseURL("hermes-iroh://\(id):1"))
        XCTAssertNil(HermesAPIClient.normalizedBaseURL("hermes-iroh://abc"))
        XCTAssertNil(HermesAPIClient.normalizedBaseURL("hermes-iroh://\(id)/api"))
        XCTAssertEqual(HermesAPIClient.normalizedBaseURL("mon-mac.tailnet.ts.net")?.absoluteString, "https://mon-mac.tailnet.ts.net")
    }

    func testApiRootAndProfilePaths() throws {
        let base = try XCTUnwrap(HermesAPIClient.normalizedBaseURL("hermes-iroh://\(id)"))
        var configuration = HermesConfiguration(baseURL: base, apiKey: "", model: "m")
        XCTAssertEqual(configuration.apiRoot.absoluteString, "hermes-iroh://\(id)")
        XCTAssertEqual(configuration.apiRoot.appendingPathComponent("api/sessions").absoluteString,
                       "hermes-iroh://\(id)/api/sessions")
        configuration.profile = "ops"
        XCTAssertEqual(configuration.apiRoot.absoluteString, "hermes-iroh://\(id)/p/ops")
        let url = configuration.apiRoot.appendingPathComponent("api/sessions")
        XCTAssertEqual(url.absoluteString, "hermes-iroh://\(id)/p/ops/api/sessions")
        XCTAssertEqual(IrohAddress.endpointID(of: url), id)
        // La requete part vers le Mac avec le meme chemin.
        let head = try HTTPRequestSerializer.head(method: "GET", url: url, headers: [], bodyLength: nil)
        XCTAssertTrue(String(decoding: head, as: UTF8.self).hasPrefix("GET /p/ops/api/sessions HTTP/1.1\r\n"))
    }

    func testSessionRoutesIrohAndOnlyIroh() {
        let session = HermesAPIClient.makeSession()
        let classes = session.configuration.protocolClasses ?? []
        XCTAssertTrue(classes.contains { $0 == IrohURLProtocol.self })
        XCTAssertTrue(IrohURLProtocol.canInit(with: URLRequest(url: URL(string: "hermes-iroh://\(id)/health")!)))
        XCTAssertFalse(IrohURLProtocol.canInit(with: URLRequest(url: URL(string: "https://mon-mac.tailnet.ts.net/health")!)))
    }

    func testBadAddressFailsWithoutNetwork() async {
        let session = HermesAPIClient.makeSession()
        do {
            _ = try await session.data(from: URL(string: "hermes-iroh://abc/health")!)
            XCTFail("attendu : erreur")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badURL)
        }
    }

    func testNotPairedMessage() {
        let error = IrohTransportError.notPaired()
        XCTAssertTrue(IrohTransportError.isNotPaired(error))
        XCTAssertFalse(IrohTransportError.isNotPaired(URLError(.timedOut)))
        XCTAssertEqual(HermesError.describe(error), IrohTransportError.notPairedMessage)
    }
}
