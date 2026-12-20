import XCTest
@testable import HermesClient

/// Bots : profils Hermes du Mac servis sous `/p/<profil>/`, chacun avec sa cle.
@MainActor
final class BotTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "hermes-bot-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        StubProtocol.lastRequest = nil
        StubProtocol.lastBody = nil
        super.tearDown()
    }

    private func session(_ id: String, title: String? = "Titre") -> RemoteSession {
        RemoteSession(id: id, source: "local", title: title, preview: nil, model: "claude",
                      startedAt: Date(timeIntervalSince1970: 1_795_399_900),
                      lastActive: Date(timeIntervalSince1970: 1_795_400_000), messageCount: 2)
    }

    // MARK: - Adresses

    func testPrincipalHasNoPrefix() {
        let configuration = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "k", model: "m")
        XCTAssertEqual(configuration.apiRoot.absoluteString, "https://mon-mac.tailnet.ts.net")
    }

    func testBotRoutesArePrefixed() async throws {
        let client = HermesAPIClient(session: StubProtocol.session())
        let configuration = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!,
                                                apiKey: "cle-main", model: "hermes-agent", profile: "main")
        _ = try await client.startRun(input: "Go", history: [], instructions: nil, idempotencyKey: "b-1",
                                      configuration: configuration)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/p/main/v1/runs")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer cle-main")
    }

    func testConfigurationUsesTheBotKey() throws {
        defaults.set("https://mon-mac.tailnet.ts.net", forKey: AppSettings.baseURLKey)
        let principal = try AppSettings.configuration(defaults: defaults)
        let bot = try AppSettings.configuration(profile: "main", defaults: defaults)
        XCTAssertNil(principal.profile)
        XCTAssertEqual(bot.profile, "main")
        XCTAssertEqual(AppSettings.apiKeyAccount(for: "main"), "hermes.apiKey.main")
        XCTAssertEqual(AppSettings.apiKeyAccount(for: nil), "hermes.apiKey")
    }

    func testProfileNormalization() {
        XCTAssertEqual(Bot.normalizedProfile(" Main "), "main")
        XCTAssertNil(Bot.normalizedProfile("default"))
        XCTAssertNil(Bot.normalizedProfile("../x"))
        XCTAssertNil(Bot.normalizedProfile(""))
    }

    func testBotsArePersistedSorted() {
        AppSettings.saveBots([Bot(profile: "zed", name: "Zed"), Bot(profile: "main", name: "Main")],
                             defaults: defaults)
        XCTAssertEqual(AppSettings.bots(defaults: defaults).map(\.profile), ["main", "zed"])
        defaults.set("zed", forKey: AppSettings.botFilterKey)
        AppSettings.removeBot(profile: "zed", defaults: defaults)
        XCTAssertEqual(AppSettings.bots(defaults: defaults).map(\.profile), ["main"])
        XCTAssertNil(defaults.string(forKey: AppSettings.botFilterKey))
    }

    // MARK: - Synchro

    func testBotChatIsFetchedWithHiddenSessions() async throws {
        let client = HermesAPIClient(session: StubProtocol.session())
        let configuration = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!,
                                                apiKey: "k", model: "m", profile: "main")
        let botChat = try await client.botChatSession(configuration: configuration)
        XCTAssertEqual(botChat?.id, "local-botchat")
        let query = StubProtocol.lastRequest?.url?.query ?? ""
        XCTAssertTrue(query.contains("include_hidden=true"))
        XCTAssertTrue(query.contains("title=Bot%20Chat"))
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/p/main/api/sessions")
    }

    func testHiddenSessionsStayOutOfTheOrdinaryList() throws {
        let json = #"{"data":[{"id":"h","title":"Bot Chat","hidden":true,"started_at":1,"last_active":2,"message_count":2}]}"#
        XCTAssertTrue(try RemoteSessionDecoder.sessions(from: Data(json.utf8)).isEmpty)
        XCTAssertEqual(try RemoteSessionDecoder.sessions(from: Data(json.utf8), includeHidden: true).map(\.id), ["h"])
    }

    func testSameSessionIDInTwoBotsStaysTwoConversations() {
        let store = ConversationStore(fileURL: nil, defaults: defaults)
        XCTAssertEqual(store.mergeRemoteSessions([session("s-1")]), 1)
        XCTAssertEqual(store.mergeRemoteSessions([session("s-1")], profile: "main"), 1)
        XCTAssertEqual(store.conversations.count, 2)
        XCTAssertEqual(Set(store.conversations.map(\.profile)), [nil, "main"])
        // Une seconde synchro ne duplique rien.
        XCTAssertEqual(store.mergeRemoteSessions([session("s-1")], profile: "main"), 0)
        XCTAssertEqual(store.conversations.count, 2)
    }

    func testDeletingABotConversationHidesItInThatBotOnly() {
        let store = ConversationStore(fileURL: nil, defaults: defaults)
        store.mergeRemoteSessions([session("s-1")], profile: "main")
        store.delete(ids: Set(store.conversations.map(\.id)))
        XCTAssertEqual(store.hiddenSessionIDs, ["main/s-1"])
        XCTAssertEqual(store.mergeRemoteSessions([session("s-1")], profile: "main"), 0)
        XCTAssertEqual(store.mergeRemoteSessions([session("s-1")]), 1)
    }

    func testLegacyConversationsDecodeAsPrincipal() throws {
        let json = #"{"id":"6A8E2A0C-1B49-4C2B-9A5B-6F3D2C1B0A99","title":"Ancienne","messages":[],"createdAt":0,"updatedAt":0}"#
        let conversation = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
        XCTAssertNil(conversation.profile)
        XCTAssertTrue(BotFilter.principal.includes(conversation))
    }

    // MARK: - Filtre et epingle

    func testFilterAndPinnedBotChat() {
        let store = ConversationStore(fileURL: nil, defaults: defaults)
        store.mergeRemoteSessions([session("p-1", title: "Principal")])
        store.mergeRemoteSessions([session("b-1", title: "Autre"), session("b-2", title: Bot.botChatTitle)],
                                  profile: "main")
        let mac = store.conversations(matching: .bot("main"))
        XCTAssertEqual(mac.count, 2)
        XCTAssertTrue(mac[0].isBotChat)
        XCTAssertEqual(store.conversations(matching: .principal).map(\.profile), [nil])
        XCTAssertEqual(store.conversations(matching: .all).count, 3)
        XCTAssertEqual(BotFilter(storage: BotFilter.bot("main").storage), .bot("main"))
        XCTAssertEqual(BotFilter.bot("main").newTaskProfile, "main")
        XCTAssertNil(BotFilter.all.newTaskProfile)
        // Un « Bot Chat » du principal n'est pas epingle.
        store.mergeRemoteSessions([session("p-2", title: Bot.botChatTitle)])
        XCTAssertEqual(store.conversations.filter(\.isBotChat).count, 1)
    }

    func testEmptyDesktopSessionsAreNotImported() {
        let store = ConversationStore(fileURL: nil, defaults: defaults)
        var empty = session("vide", title: nil)
        empty.messageCount = 0
        XCTAssertEqual(store.mergeRemoteSessions([empty], profile: "main"), 0)
        XCTAssertTrue(store.conversations.isEmpty)
        // Deja importee (anciennes versions) : retiree tant que le Mac la garde vide.
        store.upsert(Conversation(title: "Nouvelle tâche", sessionID: "vide", source: "gui", profile: "main"))
        XCTAssertEqual(store.mergeRemoteSessions([empty], profile: "main"), 1)
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testRemovingABotDropsItsConversationsWithoutHidingThem() {
        let store = ConversationStore(fileURL: nil, defaults: defaults)
        store.mergeRemoteSessions([session("b-1")], profile: "main")
        store.removeConversations(ofBot: "main")
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertEqual(store.mergeRemoteSessions([session("b-1")], profile: "main"), 1)
    }

    func testPendingRunsCarryTheirBot() {
        let store = ConversationStore(fileURL: nil, defaults: defaults)
        var answer = ChatMessage(role: .assistant, text: "", isStreaming: true)
        answer.runID = "run_bot"
        var conversation = Conversation(title: "Bot", messages: [ChatMessage(role: .user, text: "q"), answer])
        conversation.profile = "main"
        store.upsert(conversation)
        XCTAssertEqual(store.pendingRuns.first?.profile, "main")
    }
}
