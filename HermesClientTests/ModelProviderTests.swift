import XCTest
@testable import HermesClient

/// Faux serveur du lot « catalogue de modeles du chat » : garde le corps des requetes.
final class ModelProviderStub: URLProtocol {
    nonisolated(unsafe) static var bodies: [[String: Any]] = []
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ModelProviderStub.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var out = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                out.append(buffer, count: n)
            }
            data = out
        }
        if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { Self.bodies.append(json) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"run_id":"r1"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ModelProviderTests: XCTestCase {
    private func configuration(provider: String?) -> HermesConfiguration {
        HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "k",
                            model: "claude-mythos-5-2", provider: provider)
    }
    private func isolatedDefaults() -> UserDefaults {
        let name = "ModelProviderTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testRunBodyCarriesProviderWhenSet() async throws {
        ModelProviderStub.bodies = []
        let client = HermesAPIClient(session: ModelProviderStub.session())
        _ = try await client.startRun(input: "salut", history: [], instructions: nil, idempotencyKey: "i",
                                      configuration: configuration(provider: "anthropic"))
        XCTAssertEqual(ModelProviderStub.bodies.last?["provider"] as? String, "anthropic")
        XCTAssertEqual(ModelProviderStub.bodies.last?["model"] as? String, "claude-mythos-5-2")
    }

    func testRunBodyOmitsProviderWithoutOne() async throws {
        ModelProviderStub.bodies = []
        let client = HermesAPIClient(session: ModelProviderStub.session())
        _ = try await client.startRun(input: "salut", history: [], instructions: nil, idempotencyKey: "i",
                                      configuration: configuration(provider: nil))
        XCTAssertNil(ModelProviderStub.bodies.last?["provider"])
        XCTAssertEqual(ModelProviderStub.bodies.last?["model"] as? String, "claude-mythos-5-2")
    }

    func testChatCompletionsBodyWithAndWithoutProvider() throws {
        let client = HermesAPIClient(session: ModelProviderStub.session())
        let with = try client.makeChatRequest(messages: [], configuration: configuration(provider: "custom:inference.trymorse.ai"))
        let json = try JSONSerialization.jsonObject(with: with.httpBody!) as? [String: Any]
        XCTAssertEqual(json?["provider"] as? String, "custom:inference.trymorse.ai")
        let without = try client.makeChatRequest(messages: [], configuration: configuration(provider: nil))
        let plain = try JSONSerialization.jsonObject(with: without.httpBody!) as? [String: Any]
        XCTAssertNil(plain?["provider"])
    }

    func testConfigurationMigratesOldValueWithoutProvider() throws {
        let defaults = isolatedDefaults()
        defaults.set("https://mon-mac.tailnet.ts.net", forKey: AppSettings.baseURLKey)
        defaults.set("moa-fast", forKey: AppSettings.modelKey)
        let old = try AppSettings.configuration(defaults: defaults, allowLocal: true)
        XCTAssertEqual(old.model, "moa-fast")
        XCTAssertNil(old.provider)

        defaults.set("anthropic", forKey: AppSettings.modelProviderKey)
        XCTAssertEqual(try AppSettings.configuration(defaults: defaults, allowLocal: true).provider, "anthropic")

        defaults.set("  ", forKey: AppSettings.modelProviderKey)
        XCTAssertNil(try AppSettings.configuration(defaults: defaults, allowLocal: true).provider)
    }
}
