import XCTest
@testable import HermesClient

final class ManagementTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testProfilesAcceptArrayAndWrappedFormsAndIgnoreUnknownFields() throws {
        let array = try ManagementDecoder.profiles(from: data(#"[{"name":"main","display_name":"Main","x":1},{"name":"Bad Name"}]"#))
        XCTAssertEqual(array, [MgmtProfile(name: "main", displayName: "Main")])
        let wrapped = try ManagementDecoder.profiles(from: data(#"{"profiles":{"qa":{"title":"QA"},"design":{}}}"#))
        XCTAssertEqual(wrapped.map(\.name), ["design", "qa"])
        XCTAssertEqual(wrapped.last?.displayName, "QA")
    }

    func testSkillsAndKanbanColumns() throws {
        XCTAssertEqual(try ManagementDecoder.skills(from: data(#"{"skills":[{"name":"github","description":"gh"}]}"#)).first?.summary, "gh")
        let cards = try ManagementDecoder.cards(from: data(#"{"columns":[{"name":"ready","tasks":[{"id":"t_1","title":"A","assignee":"qa"}]},{"name":"done","tasks":[{"id":"t_2","status":"done"}]}]}"#))
        XCTAssertEqual(cards.map(\.status), ["ready", "done"])
        XCTAssertEqual(cards[1].title, "t_2")
    }

    func testRootUsesSameHostOnPort8443WithoutPathPrefix() {
        XCTAssertEqual(ManagementConfiguration.root(from: URL(string: "https://mon-mac.tailnet.ts.net")!)?.absoluteString,
                       "https://mon-mac.tailnet.ts.net:8443")
    }

    func testAvailabilityFollowsHealth() async {
        let configuration = ManagementConfiguration(gatewayURL: URL(string: "https://mon-mac.tailnet.ts.net")!, token: "hmc_abc")!
        let client = HermesManagementClient(session: MgmtStub.session())
        MgmtStub.handler = { request in (request.url?.path == "/api/health" ? 200 : 500, "{}") }
        let up = await client.isAvailable(configuration)
        XCTAssertTrue(up)
        MgmtStub.handler = { _ in (404, "") }
        let down = await client.isAvailable(configuration)
        XCTAssertFalse(down)
    }

    func testInvalidShapeThrows() {
        XCTAssertThrowsError(try ManagementDecoder.cards(from: data("[]")))
        XCTAssertThrowsError(try ManagementDecoder.profiles(from: data(#"{"oops":1}"#)))
    }

    func testClientSendsBearerOnMgmtPathAndMapsStatuses() async throws {
        let configuration = ManagementConfiguration(gatewayURL: URL(string: "https://mon-mac.tailnet.ts.net/v1")!, token: "hmc_abc")!
        MgmtStub.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://mon-mac.tailnet.ts.net:8443/api/profiles")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer hmc_abc")
            XCTAssertNil(request.httpBody)
            return (200, #"[{"name":"qa"}]"#)
        }
        let client = HermesManagementClient(session: MgmtStub.session())
        let profiles = try await client.profiles(configuration)
        XCTAssertEqual(profiles.first?.name, "qa")

        for (status, expected) in [(401, ManagementError.unauthorized), (404, .unavailable), (403, .unavailable), (500, .http(500))] {
            MgmtStub.handler = { _ in (status, "") }
            do { _ = try await client.skills(configuration); XCTFail("attendu \(expected)") }
            catch { XCTAssertEqual(error as? ManagementError, expected) }
        }
        do { _ = try await client.skills(ManagementConfiguration(root: configuration.root, token: "")); XCTFail() }
        catch { XCTAssertEqual(error as? ManagementError, .notConfigured) }
    }
}

final class MgmtStub: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var headers: [String: String] = [:]
    /// Corps de la derniere requete (`httpBody` est nil sous URLProtocol : le flux est lu ici).
    nonisolated(unsafe) static var lastBody = Data()
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MgmtStub.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, "")
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            Self.lastBody = data
        } else { Self.lastBody = request.httpBody ?? Data() }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: Self.headers)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
