import XCTest
@testable import HermesClient

/// Faux serveur propre au lot « capacites » (pas d'etat partage avec les autres stubs).
final class CapabilitiesStub: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CapabilitiesStub.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let (status, body) = Self.handler?(request) ?? (500, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class CapabilitiesTests: XCTestCase {
    private let skillsJSON = #"{"object":"list","data":[{"name":"github","description":"Pull requests et issues.","category":"devops"},{"name":"aspnet-core","description":"ASP.NET.","category":null},{"name":"arxiv","description":"Papiers.","category":"research","extra":1},{"nom":"sans-name"}]}"#
    private let toolsetsJSON = #"{"object":"list","platform":"api_server","data":[{"name":"web","label":"Web","description":"web_search","enabled":true,"configured":true,"tools":["web_search","web_extract"]},{"name":"video","enabled":false,"configured":true,"tools":["video_analyze"]},{"name":"x"}]}"#
    private let capabilitiesJSON = #"{"object":"hermes.api_server.capabilities","platform":"hermes-agent","model":"hermes-agent","auth":{"type":"bearer"},"features":{"run_steer":true,"run_approval_response":true,"approval_events":true,"session_resources":true,"model_options":true,"skills_api":true,"jobs_admin":false,"runs_idempotency":{"supported":true,"durable":true},"session_continuity_header":"X-Hermes-Session-Id"}}"#
    private let modelsJSON = #"{"providers":[{"slug":"anthropic","name":"Anthropic","is_current":true,"models":["claude-opus-5-5","claude-sonnet-5-5"],"authenticated":true},{"slug":"fireworks","name":"Fireworks AI","is_current":false,"models":[],"authenticated":false,"warning":"paste FIREWORKS_API_KEY to activate"},{"name":"sans-slug"}],"model":"claude-opus-5-5","provider":"anthropic"}"#
    private let healthJSON = #"{"status":"degraded","readiness":{"status":"degraded","checks":{"state_db":{"status":"ok"},"disk":{"status":"degraded","used_percent":96.5},"config":{"status":"degraded","detail":"invalid config (ScannerError)"}}},"platform":"hermes-agent","version":"1.0.2","gateway_state":"running","platforms":{"ntfy":{"state":"connected","error_code":null,"error_message":null},"telegram":{"state":"fatal","error_code":"auth","error_message":"jeton refuse","needs_attention":true}},"unknown_field":[1]}"#

    private func configuration(profile: String? = nil) -> HermesConfiguration {
        HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "cle-test", model: "m", profile: profile)
    }
    private func client() -> HermesAPIClient {
        CapabilitiesStub.requests = []
        return HermesAPIClient(session: CapabilitiesStub.session())
    }
    private func expectGET(_ path: String, body: String, profile: String? = nil) {
        CapabilitiesStub.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-test")
            XCTAssertNil(request.httpBody)
            return (200, body)
        }
    }

    // MARK: - Decodage

    func testSkillsDecodeTolerantAndGroupByCategory() throws {
        let skills = try CapabilitiesDecoder.skills(from: Data(skillsJSON.utf8))
        XCTAssertEqual(skills.map(\.name), ["arxiv", "aspnet-core", "github"])
        XCTAssertNil(skills.first { $0.name == "aspnet-core" }?.category)
        let groups = CapabilitySkill.grouped(skills, query: "")
        XCTAssertEqual(groups.map(\.category), ["devops", "research", CapabilitySkill.otherCategory])
        XCTAssertEqual(CapabilitySkill.grouped(skills, query: "PULL").flatMap(\.skills).map(\.name), ["github"])
        XCTAssertEqual(CapabilitySkill.grouped(skills, query: "Réséarch").flatMap(\.skills).map(\.name), ["arxiv"])
        XCTAssertThrowsError(try CapabilitiesDecoder.skills(from: Data(#"{"oops":1}"#.utf8)))
    }

    func testToolsetsDecodeTolerant() throws {
        let toolsets = try CapabilitiesDecoder.toolsets(from: Data(toolsetsJSON.utf8))
        XCTAssertEqual(toolsets.map(\.name), ["web", "video", "x"])
        XCTAssertEqual(toolsets[0].tools, ["web_search", "web_extract"])
        XCTAssertTrue(toolsets[0].enabled && toolsets[0].configured)
        XCTAssertFalse(toolsets[1].enabled)
        XCTAssertTrue(toolsets[1].configured)
        XCTAssertEqual(toolsets[2].displayName, "x")
        XCTAssertFalse(toolsets[2].enabled)
        XCTAssertTrue(toolsets[2].tools.isEmpty)
    }

    func testServerCapabilitiesFlags() throws {
        let capabilities = try CapabilitiesDecoder.capabilities(from: Data(capabilitiesJSON.utf8))
        XCTAssertEqual(capabilities.platform, "hermes-agent")
        XCTAssertTrue(capabilities.runSteer)
        XCTAssertTrue(capabilities.runApproval)
        XCTAssertTrue(capabilities.approvalEvents)
        XCTAssertTrue(capabilities.sessionResources)
        XCTAssertTrue(capabilities.runsIdempotency)   // objet {supported:true}
        XCTAssertFalse(capabilities.jobsAdmin)
        XCTAssertFalse(capabilities.sessionFork)      // absent = faux
        XCTAssertFalse(capabilities.isEnabled("cle_inconnue"))
        XCTAssertFalse(capabilities.isEnabled("session_continuity_header")) // chaine : pas un booleen
        XCTAssertThrowsError(try CapabilitiesDecoder.capabilities(from: Data("[]".utf8)))
        // Un serveur sans `features` donne un jeu vide, sans echec.
        XCTAssertFalse(try CapabilitiesDecoder.capabilities(from: Data("{}".utf8)).runSteer)
    }

    func testModelOptionsFilterAuthenticatedAndSearch() throws {
        let options = try CapabilitiesDecoder.modelOptions(from: Data(modelsJSON.utf8))
        XCTAssertEqual(options.providers.map(\.slug), ["anthropic", "fireworks"])
        XCTAssertEqual(options.currentModel, "claude-opus-5-5")
        XCTAssertEqual(options.currentProvider, "anthropic")
        XCTAssertTrue(options.providers[0].isCurrent)
        XCTAssertEqual(options.providers[1].warning, "paste FIREWORKS_API_KEY to activate")
        XCTAssertEqual(options.visibleProviders(showAll: false, query: "").map(\.slug), ["anthropic"])
        XCTAssertEqual(options.visibleProviders(showAll: true, query: "").map(\.slug), ["anthropic", "fireworks"])
        XCTAssertEqual(options.visibleProviders(showAll: true, query: "fire").map(\.slug), ["fireworks"])
        let sonnet = options.visibleProviders(showAll: false, query: "sonnet")
        XCTAssertEqual(sonnet.first?.models, ["claude-sonnet-5-5"])
        XCTAssertTrue(options.isCurrent(provider: "anthropic", model: "claude-opus-5-5"))
        XCTAssertFalse(options.isCurrent(provider: "anthropic", model: "claude-sonnet-5-5"))
        XCTAssertFalse(options.isCurrent(provider: "openrouter", model: "claude-opus-5-5"))
    }

    func testHealthDecodeAndCauses() throws {
        let health = try CapabilitiesDecoder.health(from: Data(healthJSON.utf8))
        XCTAssertEqual(health.status, "degraded")
        XCTAssertFalse(health.isHealthy)
        XCTAssertEqual(health.version, "1.0.2")
        XCTAssertEqual(health.gatewayState, "running")
        XCTAssertEqual(health.platforms.map(\.name), ["ntfy", "telegram"])
        XCTAssertEqual(health.platforms[1].errorMessage, "jeton refuse")
        XCTAssertTrue(health.platforms[1].needsAttention)
        XCTAssertFalse(health.platforms[0].needsAttention)
        // Causes : seulement les controles non « ok », avec leur detail si fourni.
        XCTAssertEqual(health.problems.map(\.name), ["config", "disk"])
        XCTAssertEqual(health.problems.first?.detail, "invalid config (ScannerError)")
        let minimal = try CapabilitiesDecoder.health(from: Data(#"{"status":"ok"}"#.utf8))
        XCTAssertTrue(minimal.isHealthy)
        XCTAssertTrue(minimal.problems.isEmpty)
    }

    // MARK: - Endpoints

    func testSkillsEndpoint() async throws {
        expectGET("/v1/skills", body: skillsJSON)
        let skills = try await client().skills(configuration: configuration())
        XCTAssertEqual(skills.count, 3)
        XCTAssertEqual(CapabilitiesStub.requests.count, 1)
    }

    func testToolsetsEndpointWithProfilePrefix() async throws {
        expectGET("/p/coder/v1/toolsets", body: toolsetsJSON)
        let toolsets = try await client().toolsets(configuration: configuration(profile: "coder"))
        XCTAssertEqual(toolsets.count, 3)
    }

    func testCapabilitiesEndpoint() async throws {
        expectGET("/v1/capabilities", body: capabilitiesJSON)
        let capabilities = try await client().serverCapabilities(configuration: configuration())
        XCTAssertTrue(capabilities.runSteer)
    }

    func testModelOptionsEndpoint() async throws {
        expectGET("/api/model/options", body: modelsJSON)
        let options = try await client().modelOptions(configuration: configuration())
        XCTAssertEqual(options.providers.count, 2)
        // Meme inventaire que le selecteur du desktop : fournisseurs non configures exclus.
        XCTAssertEqual(CapabilitiesStub.requests.last?.url?.query, "include_unconfigured=false")
    }

    func testHealthEndpoint() async throws {
        expectGET("/health/detailed", body: healthJSON)
        let health = try await client().detailedHealth(configuration: configuration())
        XCTAssertEqual(health.version, "1.0.2")
    }

    func testErrorStatusesMap() async {
        for (status, expected) in [(401, HermesError.unauthorized), (500, HermesError.http(status: 500, message: "boom"))] {
            CapabilitiesStub.handler = { _ in (status, "boom") }
            do { _ = try await client().skills(configuration: configuration()); XCTFail() }
            catch { XCTAssertEqual(error as? HermesError, expected) }
        }
        CapabilitiesStub.handler = { _ in (200, "pas du json") }
        do { _ = try await client().toolsets(configuration: configuration()); XCTFail() }
        catch { XCTAssertEqual(error as? HermesError, .invalidResponse) }
    }

    // MARK: - Cache par profil

    func testCapabilitiesCacheIsPerProfile() throws {
        let suite = "hermes-capabilities-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = ServerCapabilitiesCache(defaults: defaults)
        XCTAssertNil(cache.load(profile: nil))
        let capabilities = try CapabilitiesDecoder.capabilities(from: Data(capabilitiesJSON.utf8))
        cache.save(capabilities, profile: "coder")
        XCTAssertNil(cache.load(profile: nil))
        XCTAssertNil(cache.load(profile: "autre"))
        XCTAssertEqual(cache.load(profile: "coder"), capabilities)
        // Un cache d'un format inconnu est ignore, jamais fatal.
        defaults.set(Data("nimporte quoi".utf8), forKey: ServerCapabilitiesCache.key(profile: "coder"))
        XCTAssertNil(cache.load(profile: "coder"))
    }

    func testRefreshFallsBackToCacheWhenServerLacksEndpoint() async throws {
        let suite = "hermes-capabilities-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = ServerCapabilitiesCache(defaults: defaults)
        expectGET("/v1/capabilities", body: capabilitiesJSON)
        let fresh = try await cache.refresh(client: client(), configuration: configuration())
        XCTAssertEqual(fresh?.runSteer, true)
        CapabilitiesStub.handler = { _ in (404, "") }
        let cached = try await cache.refresh(client: client(), configuration: configuration())
        XCTAssertEqual(cached, fresh)
        let other = try await cache.refresh(client: client(), configuration: configuration(profile: "coder"))
        XCTAssertNil(other)
    }

    // MARK: - Etat des vues

    @MainActor
    func testViewModelLoadsAndReportsFailure() async {
        let model = CapabilitiesViewModel(profile: nil, client: client(), configuration: { [self] _ in configuration() })
        expectGET("/v1/skills", body: skillsJSON)
        await model.loadSkills()
        XCTAssertEqual(model.skills.count, 3)
        XCTAssertEqual(model.skillsPhase, .loaded)
        CapabilitiesStub.handler = { _ in (401, "") }
        await model.loadSkills()
        XCTAssertEqual(model.skillsPhase, .failed(HermesError.describe(HermesError.unauthorized)))
        XCTAssertEqual(model.skills.count, 3, "la liste deja chargee reste affichee")
    }

    /// Le fournisseur courant passe en tete et son modele courant en premier : sinon le modele
    /// utilise est enfoui sous des dizaines de modeles d'autres fournisseurs.
    func testCurrentProviderAndModelComeFirst() {
        let options = ModelOptions(
            providers: [
                ModelProvider(slug: "nous", name: "Nous Portal", isCurrent: false, models: ["a", "b"], authenticated: true),
                ModelProvider(slug: "anthropic", name: "Anthropic", isCurrent: true,
                              models: ["claude-opus-5-5", "claude-mythos-5-2"], authenticated: true),
                ModelProvider(slug: "openai", name: "OpenAI", isCurrent: false, models: ["c"], authenticated: true)
            ],
            currentModel: "claude-mythos-5-2", currentProvider: "anthropic")
        let visible = options.visibleProviders(showAll: false, query: "")
        XCTAssertEqual(visible.map(\.slug), ["anthropic", "nous", "openai"])
        XCTAssertEqual(visible.first?.models, ["claude-mythos-5-2", "claude-opus-5-5"])
        XCTAssertEqual(options.visibleProviders(showAll: false, query: "mythos").first?.models, ["claude-mythos-5-2"])
    }
}
