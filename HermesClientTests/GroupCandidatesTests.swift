import XCTest
@testable import HermesClient

@MainActor
final class GroupCandidatesTests: XCTestCase {
    private func model(bots: [Bot] = [], profiles: @escaping () async throws -> [MgmtProfile]) -> NewGroupViewModel {
        NewGroupViewModel(bots: bots, client: HermesAPIClient(), directory: GroupDirectory(), profiles: profiles, privateProfiles: { ["Confidentiel"] }) {
            HermesConfiguration(baseURL: URL(string: "https://mac.example")!, apiKey: "k", model: "m")
        }
    }

    func testMacProfilesBecomeSelectableWithoutAnyKeyAndExcludeConfiguredProfile() async {
        let vm = model(bots: [Bot(profile: "main", name: "Main")]) {
            [MgmtProfile(name: "qa", displayName: "QA"), MgmtProfile(name: "main", displayName: "Main"),
             MgmtProfile(name: "Confidentiel", displayName: "Confidentiel"), MgmtProfile(name: "design", displayName: "Design")]
        }
        await vm.loadProfiles()
        XCTAssertEqual(vm.bots.map(\.profile), ["design", "main", "qa"])
        XCTAssertFalse(vm.profilesUnavailable)
        vm.name = "Equipe"
        vm.toggle("qa"); vm.toggle("design")
        XCTAssertEqual(vm.selectedProfiles, ["design", "qa"])
        XCTAssertTrue(vm.canCreate)
    }

    func testManualEntryIsTheFallbackWhenProxyIsUnreachable() async {
        let vm = model { throw ManagementError.notConfigured }
        await vm.loadProfiles()
        XCTAssertTrue(vm.profilesUnavailable)
        XCTAssertTrue(vm.bots.isEmpty)

        vm.manualName = "  QA "
        vm.addManualMember()
        vm.manualName = "design"
        vm.addManualMember()
        XCTAssertEqual(vm.selectedProfiles, ["design", "qa"])
        XCTAssertNil(vm.manualError)

        vm.manualName = "qa"          // doublon : ni nouvelle ligne ni erreur
        vm.addManualMember()
        XCTAssertEqual(vm.bots.count, 2)

        for invalid in ["confidentiel", "CONFIDENTIEL", "default", "a b", "../x", ""] {
            vm.manualName = invalid
            vm.addManualMember()
            XCTAssertNotNil(vm.manualError, invalid)
        }
        XCTAssertEqual(vm.bots.count, 2)
    }
}
