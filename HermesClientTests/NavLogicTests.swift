import XCTest
@testable import HermesClient

final class NavLogicTests: XCTestCase {
    func testSectionOrder() {
        XCTAssertEqual(NavMoreSection.allCases, [.mac, .management, .settings, .about])
        XCTAssertEqual(NavMoreSection.mac.title, "Mac")
        XCTAssertEqual(NavMoreSection.management.title, "Gestion")
        XCTAssertEqual(NavMoreSection.settings.title, "Réglages")
        XCTAssertEqual(NavMoreSection.about.title, "À propos")
    }

    func testMacEntriesOrder() {
        XCTAssertEqual(NavMacEntry.allCases, [.status, .cron, .skills, .toolsets, .models])
        XCTAssertEqual(NavMacEntry.allCases.map(\.title),
                       ["État du Mac", "Tâches planifiées", "Skills", "Outils", "Modèles"])
        XCTAssertEqual(Set(NavMacEntry.allCases.map(\.symbol)).count, 5)
    }

    func testBotChoiceOptionsStartWithPrincipal() {
        let bots = [Bot(profile: "qa", name: "QA"), Bot(profile: "dev", name: "Dev")]
        let options = NavBotChoice.options(bots: bots)
        XCTAssertEqual(options.map(\.profile), [nil, "qa", "dev"])
        XCTAssertEqual(options.map(\.name), [Bot.principalName, "QA", "Dev"])
        XCTAssertEqual(NavBotChoice.options(bots: []).count, 1)
    }

    func testPickerShownOnlyWithSeveralBots() {
        XCTAssertFalse(NavBotChoice.showsPicker(bots: []))
        XCTAssertTrue(NavBotChoice.showsPicker(bots: [Bot(profile: "qa", name: "QA")]))
    }

    func testResolveFallsBackToPrincipalWhenBotRemoved() {
        let bots = [Bot(profile: "qa", name: "QA")]
        XCTAssertEqual(NavBotChoice.resolve("qa", bots: bots), "qa")
        XCTAssertNil(NavBotChoice.resolve("gone", bots: bots))
        XCTAssertNil(NavBotChoice.resolve("", bots: bots))
        XCTAssertNil(NavBotChoice.resolve(nil, bots: bots))
    }

    func testStoredProfileRoundTrip() {
        XCTAssertNil(NavBotChoice.profile(fromStored: ""))
        XCTAssertEqual(NavBotChoice.profile(fromStored: "qa"), "qa")
        XCTAssertEqual(NavBotChoice.stored(nil), "")
        XCTAssertEqual(NavBotChoice.stored("qa"), "qa")
    }

    func testPlurals() {
        XCTAssertEqual(NavText.count(0, "message", "messages"), "0 message")
        XCTAssertEqual(NavText.count(1, "message", "messages"), "1 message")
        XCTAssertEqual(NavText.count(2, "message", "messages"), "2 messages")
        XCTAssertEqual(NavText.count(1, "modèle", "modèles"), "1 modèle")
    }

    func testGatewayStatus() {
        XCTAssertEqual(NavText.gateway(true).label, "En marche")
        XCTAssertEqual(NavText.gateway(false).label, "Arrêté")
        XCTAssertEqual(NavText.gateway(nil).label, "Inconnu")
        XCTAssertNotEqual(NavText.gateway(true).symbol, NavText.gateway(false).symbol)
        XCTAssertNotEqual(NavText.gateway(nil).symbol, NavText.gateway(false).symbol)
    }

    func testSaveErrorBannerMessage() {
        XCTAssertNil(NavText.saveErrorMessage(nil))
        XCTAssertNil(NavText.saveErrorMessage("  "))
        let message = NavText.saveErrorMessage("Disque plein")
        XCTAssertEqual(message, "Sauvegarde impossible : Disque plein. Tes données restent en mémoire et une nouvelle tentative aura lieu à la prochaine modification.")
    }

    func testKanbanStatusTitle() {
        XCTAssertEqual(NavText.statusTitle("in_progress"), "In progress")
        XCTAssertEqual(NavText.statusTitle("done"), "Done")
    }
}
