import UIKit
import XCTest
@testable import HermesClient

/// Lot 1 : liste des Bots (proxy :8443) et pieces jointes de `/v1/runs`.
final class Lot1Tests: XCTestCase {
    private let configuration = ManagementConfiguration(gatewayURL: URL(string: "https://mon-mac.tailnet.ts.net")!, token: "hmc_abc")!
    private func data(_ json: String) -> Data { Data(json.utf8) }

    override func setUp() { MgmtStub.headers = [:]; MgmtStub.handler = nil }

    // MARK: Bots

    func testProfilesDecodeRealShape() throws {
        let json = #"{"profiles":[{"name":"default","is_default":true,"model":"claude-opus-5-5","provider":"anthropic","skill_count":12,"gateway_running":true,"description":"Chef","display_name":"Main","bot_title":"Chef d'orchestre","has_alias":false,"futur":1},{"name":"qa","is_default":false}]}"#
        let profiles = try ManagementDecoder.profiles(from: data(json))
        XCTAssertEqual(profiles.map(\.name), ["default", "qa"])
        XCTAssertEqual(profiles[0].displayName, "Main")
        XCTAssertEqual(profiles[0].model, "claude-opus-5-5")
        XCTAssertEqual(profiles[0].skillCount, 12)
        XCTAssertEqual(profiles[0].gatewayRunning, true)
        XCTAssertTrue(profiles[0].isDefault)
        XCTAssertNil(profiles[1].model)
        XCTAssertEqual(profiles[1].displayName, "qa")
    }

    func testProfileDetailIsAnElementOfTheListNeverARequestByName() async throws {
        var paths: [String] = []
        MgmtStub.handler = { request in paths.append(request.url!.path); return (200, #"{"profiles":[{"name":"qa","model":"m"}]}"#) }
        let client = HermesManagementClient(session: MgmtStub.session())
        let found = try await client.profile(named: "qa", configuration)
        let missing = try await client.profile(named: "ghost", configuration)
        XCTAssertEqual(found?.model, "m")
        XCTAssertNil(missing)
        XCTAssertEqual(paths, ["/api/profiles", "/api/profiles"])
    }

    func testActiveProfile() async throws {
        MgmtStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/profiles/active")
            return (200, #"{"active":"hermesios","current":"default"}"#)
        }
        let active = try await HermesManagementClient(session: MgmtStub.session()).activeProfile(configuration)
        XCTAssertEqual(active, "hermesios")
        XCTAssertThrowsError(try ManagementDecoder.activeProfile(from: data("{}")))
    }

    func testSidebarDecodingAndQuery() async throws {
        let json = #"{"recents":{"sessions":[{"id":"s1","profile_name":"qa","title":null,"message_count":4,"last_activity_at":1796165000.5,"x":{}},{"title":"sans id"}],"profiles_usage":{"qa":{"cost_usd":1.5},"bad":3}}}"#
        MgmtStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/profiles/sessions/sidebar")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first { $0.name == "recents_limit" }?.value, "5")
            XCTAssertEqual(items.first { $0.name == "recents_profile" }?.value, "qa")
            return (200, json)
        }
        let sidebar = try await HermesManagementClient(session: MgmtStub.session())
            .sidebar(recentsProfile: "qa", limit: 5, configuration)
        XCTAssertEqual(sidebar.sessions.count, 1)
        XCTAssertEqual(sidebar.sessions[0].profile, "qa")
        XCTAssertNil(sidebar.sessions[0].title)
        XCTAssertEqual(sidebar.sessions[0].lastActivity, Date(timeIntervalSince1970: 1796165000.5))
        XCTAssertEqual(sidebar.costByProfile, ["qa": 1.5])
        XCTAssertThrowsError(try ManagementDecoder.sidebar(from: data(#"{"recents":{}}"#)))
    }

    func testRateLimitCarriesRetryAfterAndFallbacks() async {
        let client = HermesManagementClient(session: MgmtStub.session())
        MgmtStub.headers = ["Retry-After": "7"]
        MgmtStub.handler = { _ in (429, "") }
        do { _ = try await client.profiles(configuration); XCTFail() }
        catch { XCTAssertEqual(error as? ManagementError, .rateLimited(retryAfter: 7)) }
        MgmtStub.headers = [:]
        do { _ = try await client.activeProfile(configuration); XCTFail() }
        catch { XCTAssertEqual(error as? ManagementError, .rateLimited(retryAfter: nil)) }
        for path in [403, 404] {
            MgmtStub.handler = { _ in (path, "") }
            do { _ = try await client.sidebar(configuration); XCTFail() }
            catch { XCTAssertEqual(error as? ManagementError, .unavailable) }
        }
    }

    func testCapabilitiesAreTolerant() async {
        XCTAssertEqual(ManagementCapabilities.decode(data(#"{"ok":true,"displayVersion":"0.23.5"}"#)),
                       ManagementCapabilities(version: "0.23.5"))
        XCTAssertEqual(ManagementCapabilities.decode(data("pas du json")), ManagementCapabilities())
        let client = HermesManagementClient(session: MgmtStub.session())
        MgmtStub.handler = { _ in (404, "") }
        let missing = await client.capabilities(configuration)
        XCTAssertNil(missing)
    }

    // MARK: Jeton

    func testManagementTokenIsStoredWhenUnlockedThisDeviceOnly() throws {
        let previous = KeychainStore.read(account: AppSettings.mgmtTokenAccount)
        defer { if let previous { try? AppSettings.saveMgmtToken(previous) } else { AppSettings.clearMgmtToken() } }
        try AppSettings.saveMgmtToken("hmc_0123abcd_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.attilakrb.hermesclient",
            kSecAttrAccount as String: AppSettings.mgmtTokenAccount,
            kSecReturnAttributes as String: true,
        ]
        var item: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &item), errSecSuccess)
        let attributes = item as? [String: Any]
        XCTAssertEqual(attributes?[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        // La cle API reste lisible en arriere-plan (invariant README).
        try KeychainStore.save("k", account: "lot1.test.apikey")
        defer { KeychainStore.delete(account: "lot1.test.apikey") }
        var other: CFTypeRef?
        var q2 = query; q2[kSecAttrAccount as String] = "lot1.test.apikey"
        XCTAssertEqual(SecItemCopyMatching(q2 as CFDictionary, &other), errSecSuccess)
        XCTAssertEqual((other as? [String: Any])?[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    // MARK: Images et corps du run

    private func jpegData(side: Int) -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side / 2), format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
        }
        return image.pngData()!
    }

    func testLargeImageIsDownscaledTo2048AndUnder4MB() throws {
        let pending = try AttachmentPreparer.prepareImage(jpegData(side: 4000), filename: "IMG_1.HEIC")
        let image = try XCTUnwrap(UIImage(data: pending.data))
        XCTAssertEqual(max(image.size.width * image.scale, image.size.height * image.scale), 2048)
        XCTAssertLessThanOrEqual(pending.data.count, AttachmentPreparer.maxImageBytes)
        XCTAssertEqual(pending.filename, "IMG_1.jpg")
        XCTAssertEqual(pending.mimeType, "image/jpeg")
        XCTAssertTrue(AttachmentPreparer.dataURL(pending).hasPrefix("data:image/jpeg;base64,"))
    }

    func testSmallImageKeepsItsSizeAndGarbageIsRejected() throws {
        let image = try XCTUnwrap(UIImage(data: AttachmentPreparer.prepareImage(jpegData(side: 100)).data))
        XCTAssertEqual(image.size.width * image.scale, 100)
        XCTAssertThrowsError(try AttachmentPreparer.prepareImage(Data("nope".utf8))) {
            XCTAssertEqual($0 as? AttachmentError, .unreadableImage)
        }
        XCTAssertThrowsError(try AttachmentPreparer.prepareFile(Data(count: AttachmentPreparer.maxTextFileBytes + 1), filename: "x")) {
            XCTAssertEqual($0 as? AttachmentError, .tooLarge)
        }
    }

    func testRunInputEncodingTextOnlyAndWithImages() throws {
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(["x": RunInput.text("salut")])) as? [String: Any]
        XCTAssertEqual(plain?["x"] as? String, "salut")
        let multi = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(["x": RunInput(text: "regarde", imageDataURLs: ["data:image/jpeg;base64,AAA"])])) as? [String: Any]
        let message = (multi?["x"] as? [[String: Any]])?.first
        XCTAssertEqual(message?["role"] as? String, "user")
        let parts = message?["content"] as? [[String: Any]]
        XCTAssertEqual(parts?.count, 2)
        XCTAssertEqual(parts?[0]["type"] as? String, "text")
        XCTAssertEqual(parts?[0]["text"] as? String, "regarde")
        XCTAssertEqual(parts?[1]["type"] as? String, "image_url")
        XCTAssertEqual((parts?[1]["image_url"] as? [String: Any])?["url"] as? String, "data:image/jpeg;base64,AAA")
    }

    func testStartRunPostsImagePartsToTheGatewayWithoutManagementToken() async throws {
        let session = MgmtStub.session()
        MgmtStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/runs")
            XCTAssertNil(request.url?.port == 8443 ? "port" : nil)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-api")
            return (200, #"{"run_id":"run_1"}"#)
        }
        let client = HermesAPIClient(session: session)
        let gateway = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "cle-api", model: "m")
        let runID = try await client.startRun(input: "Décris", history: [], instructions: nil, idempotencyKey: "k",
                                              imageDataURLs: ["data:image/jpeg;base64,AAA"], configuration: gateway)
        XCTAssertEqual(runID, "run_1")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: MgmtStub.lastBody) as? [String: Any])
        let message = try XCTUnwrap((body["input"] as? [[String: Any]])?.first)
        XCTAssertEqual((message["content"] as? [[String: Any]])?.last?["type"] as? String, "image_url")
        XCTAssertFalse(String(decoding: MgmtStub.lastBody, as: UTF8.self).contains("hmc_"))

        // Sans image : `input` reste une simple chaine (corps inchange).
        _ = try await client.startRun(input: "Salut", history: [], instructions: nil, idempotencyKey: "k2", configuration: gateway)
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: MgmtStub.lastBody) as? [String: Any])
        XCTAssertEqual(plain["input"] as? String, "Salut")
    }

    // MARK: Modele de conversation

    func testOldSavedMessagesWithoutAttachmentsStillDecode() throws {
        var message = ChatMessage(role: .user, text: "a")
        XCTAssertNil(message.attachments)
        let old = try JSONEncoder().encode(message)
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: old).attachments)
        message.attachments = [ChatAttachment(filename: "a.png", kind: .image, size: 3)]
        let round = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(round.attachments?.first?.filename, "a.png")
    }

    @MainActor func testViewModelAttachmentRules() throws {
        let model = ChatViewModel(store: ConversationStore(fileURL: nil), managementConfiguration: { nil })
        XCTAssertFalse(model.canSend)
        model.addImage(jpegData(side: 50))
        XCTAssertTrue(model.canSend)
        model.addFile(Data("x".utf8), filename: "a.txt")
        XCTAssertEqual(model.attachments.count, 2)
        XCTAssertNil(model.attachmentError)
        model.removeAttachment(model.attachments[1].id)
        for _ in 0..<AttachmentPreparer.maxCount { model.addImage(jpegData(side: 50)) }
        XCTAssertEqual(model.attachments.count, AttachmentPreparer.maxCount)
        XCTAssertEqual(model.attachmentError, AttachmentError.tooMany.errorDescription)
        model.removeAttachment(model.attachments[0].id)
        XCTAssertEqual(model.attachments.count, AttachmentPreparer.maxCount - 1)
        model.addImage(Data("pas une image".utf8))
        XCTAssertEqual(model.attachmentError, AttachmentError.unreadableImage.errorDescription)
    }
}
