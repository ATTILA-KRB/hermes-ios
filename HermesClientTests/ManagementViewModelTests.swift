import XCTest
@testable import HermesClient

@MainActor
final class ManagementViewModelTests: XCTestCase {
    private let configuration = ManagementConfiguration(gatewayURL: URL(string: "https://mon-mac.tailnet.ts.net")!, token: "hmc_x")!

    private func model(unauthorized: @escaping () -> Void = {}) -> ManagementViewModel {
        ManagementViewModel(client: HermesManagementClient(session: MgmtStub.session()),
                            configuration: { self.configuration }, onUnauthorized: unauthorized)
    }

    func testLoadsAllListsAndGroupsCardsInFlowOrder() async {
        MgmtStub.handler = { request in
            switch request.url?.path {
            case "/api/profiles": return (200, #"[{"name":"qa"}]"#)
            case "/api/skills": return (200, #"[{"name":"github"}]"#)
            case "/api/plugins/kanban/board":
                return (200, #"{"tasks":[{"id":"t_1","status":"done"},{"id":"t_2","status":"ready"},{"id":"t_3","status":"zzz"}]}"#)
            default: return (200, "{}")
            }
        }
        let model = model()
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.cardSections.map(\.status), ["ready", "done", "zzz"])
        XCTAssertEqual(model.profiles.count, 1)
    }

    func testMissingRouteKeepsOtherListsWithoutError() async {
        MgmtStub.handler = { request in
            switch request.url?.path {
            case "/api/skills": return (404, "")
            case "/api/profiles": return (200, #"[{"name":"qa"}]"#)
            default: return (200, #"{"tasks":[]}"#)
            }
        }
        let model = model()
        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.profiles.count, 1)
        XCTAssertTrue(model.skills.isEmpty)
    }

    func testHealthDownMeansUnavailableAndRevokedTokenIsCleared() async {
        MgmtStub.handler = { _ in (404, "") }
        let hidden = model()
        await hidden.load()
        XCTAssertEqual(hidden.phase, .unavailable)

        var cleared = false
        MgmtStub.handler = { request in request.url?.path == "/api/health" ? (200, "{}") : (401, "") }
        let revoked = model { cleared = true }
        await revoked.load()
        XCTAssertEqual(revoked.phase, .unauthorized)
        XCTAssertTrue(cleared)
    }
}
