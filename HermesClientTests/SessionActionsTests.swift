import XCTest
@testable import HermesClient

/// Faux serveur du lot « sessions » : un gestionnaire par test, sans etat partage avec les autres lots.
final class SessionActionsStub: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest, Data?) -> (Int, String))?
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data?)] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SessionActionsStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            body = data
        }
        Self.requests.append((request, body))
        let (status, text) = Self.handler?(request, body) ?? (500, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class SessionActionsTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private let host = URL(string: "https://mon-mac.tailnet.ts.net")!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("session-actions-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "hermes-session-actions-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        SessionActionsStub.handler = nil
        SessionActionsStub.requests = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var client: HermesAPIClient { HermesAPIClient(session: SessionActionsStub.session()) }
    private func configuration(_ profile: String? = nil) -> HermesConfiguration {
        HermesConfiguration(baseURL: host, apiKey: "cle-de-test", model: "hermes-agent", profile: profile)
    }
    private let provide: (String?) -> HermesConfiguration? = { profile in
        HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "cle-de-test",
                            model: "hermes-agent", profile: profile)
    }
    private func makeStore() -> ConversationStore {
        ConversationStore(fileURL: directory.appendingPathComponent("conversations.json"), defaults: defaults)
    }
    private func json(_ data: Data?) -> [String: Any] {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    private func remote(_ id: String, count: Int = 3, title: String? = "Titre") -> RemoteSession {
        RemoteSession(id: id, source: "api_server", title: title, preview: nil, model: nil,
                      startedAt: Date(timeIntervalSince1970: 1_795_400_000),
                      lastActive: Date(timeIntervalSince1970: 1_795_400_100), messageCount: count)
    }
    private func mirrored(_ store: ConversationStore, sessionID: String = "s1", title: String = "Titre") -> Conversation {
        store.mergeRemoteSessions([remote(sessionID, title: title)])
        return store.conversations.first { $0.sessionID == sessionID }!
    }

    // MARK: - Endpoints

    func testRenameSendsPatchWithTitleAndBearer() async throws {
        SessionActionsStub.handler = { _, _ in
            (200, #"{"object":"hermes.session","session":{"id":"s1","title":"Nouveau nom","message_count":3}}"#)
        }
        let title = try await client.renameSession(id: "s1", title: "Nouveau nom", configuration: configuration())
        let sent = try XCTUnwrap(SessionActionsStub.requests.first)
        XCTAssertEqual(sent.request.httpMethod, "PATCH")
        XCTAssertEqual(sent.request.url?.path, "/api/sessions/s1")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-de-test")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(json(sent.body)["title"] as? String, "Nouveau nom")
        XCTAssertEqual(json(sent.body).count, 1)
        XCTAssertEqual(title, "Nouveau nom")
    }

    func testRenameOnBotUsesProfilePrefixAndSurfacesServerError() async {
        SessionActionsStub.handler = { _, _ in
            (400, #"{"error":{"message":"Title already in use","code":"invalid_title"}}"#)
        }
        do {
            _ = try await client.renameSession(id: "s1", title: "Doublon", configuration: configuration("main"))
            XCTFail("une erreur etait attendue")
        } catch {
            XCTAssertEqual(error as? HermesError, .http(status: 400, message: "Title already in use"))
        }
        XCTAssertEqual(SessionActionsStub.requests.first?.request.url?.path, "/p/main/api/sessions/s1")
    }

    func testDeleteSendsDeleteAndDecodesDeletedFlag() async throws {
        SessionActionsStub.handler = { _, _ in
            (200, #"{"object":"hermes.session.deleted","id":"s1","deleted":true}"#)
        }
        let deleted = try await client.deleteSession(id: "s1", configuration: configuration())
        let sent = try XCTUnwrap(SessionActionsStub.requests.first)
        XCTAssertEqual(sent.request.httpMethod, "DELETE")
        XCTAssertEqual(sent.request.url?.path, "/api/sessions/s1")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-de-test")
        XCTAssertTrue(deleted)
        SessionActionsStub.handler = { _, _ in (200, #"{"object":"hermes.session.deleted","id":"s1","deleted":false}"#) }
        let again = try await client.deleteSession(id: "s1", configuration: configuration())
        XCTAssertFalse(again)
    }

    func testForkSendsPostAndDecodesNewSession() async throws {
        SessionActionsStub.handler = { _, _ in
            (201, #"""
            {"object":"hermes.session","session":{"id":"api_1795_ab12cd34","source":"api_server","title":"Titre fork",
             "started_at":1795400200.5,"last_active":1795400200.5,"message_count":3,"parent_session_id":"s1",
             "hidden":false,"archived":false,"future_field":{"x":1}}}
            """#)
        }
        let fork = try await client.forkSession(id: "s1", configuration: configuration())
        let sent = try XCTUnwrap(SessionActionsStub.requests.first)
        XCTAssertEqual(sent.request.httpMethod, "POST")
        XCTAssertEqual(sent.request.url?.path, "/api/sessions/s1/fork")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-de-test")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertTrue(json(sent.body).isEmpty)
        XCTAssertEqual(fork.id, "api_1795_ab12cd34")
        XCTAssertEqual(fork.displayTitle, "Titre fork")
        XCTAssertEqual(fork.messageCount, 3)
    }

    func testForkRejectsResponseWithoutSession() async {
        SessionActionsStub.handler = { _, _ in (201, #"{"object":"hermes.session"}"#) }
        do {
            _ = try await client.forkSession(id: "s1", configuration: configuration())
            XCTFail("une erreur etait attendue")
        } catch {
            XCTAssertEqual(error as? HermesError, .invalidResponse)
        }
    }

    func testModelLockSendsProviderModelAndRequireLock() async throws {
        SessionActionsStub.handler = { _, _ in
            (200, #"""
            {"object":"hermes.session.model_lock","session_id":"s1","runtime":{"provider":"anthropic",
             "model":"claude-opus","route_source":"raw_request","requested":{"provider":"anthropic","model":"claude-opus"},
             "model_lock":"accepted"}}
            """#)
        }
        let lock = try await client.lockSessionModel(id: "s1", provider: "anthropic", model: "claude-opus",
                                                     configuration: configuration())
        let sent = try XCTUnwrap(SessionActionsStub.requests.first)
        XCTAssertEqual(sent.request.httpMethod, "POST")
        XCTAssertEqual(sent.request.url?.path, "/api/sessions/s1/model")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-de-test")
        let body = json(sent.body)
        XCTAssertEqual(body["provider"] as? String, "anthropic")
        XCTAssertEqual(body["model"] as? String, "claude-opus")
        XCTAssertEqual(body["require_model_lock"] as? Bool, true)
        XCTAssertEqual(lock, SessionModelLock(provider: "anthropic", model: "claude-opus"))
    }

    func testModelLockRefusedWhenNotAccepted() async {
        SessionActionsStub.handler = { _, _ in
            (409, #"{"error":{"message":"Requested Browser model lock cannot be routed","code":"model_lock_unavailable"}}"#)
        }
        do {
            _ = try await client.lockSessionModel(id: "s1", provider: "x", model: "y", configuration: configuration())
            XCTFail("une erreur etait attendue")
        } catch {
            guard case .http(let status, _) = error as? HermesError else { return XCTFail("erreur HTTP attendue") }
            XCTAssertEqual(status, 409)
        }
    }

    // MARK: - Ancien format

    func testOldConversationJSONDecodesWithNewFieldsEmpty() throws {
        let old = #"""
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","title":"Ancienne","createdAt":780000000,"updatedAt":780000100,
         "messages":[],"number":4,"sessionID":"s9","source":"local","remoteMessageCount":2,"needsReload":false}
        """#
        let conversation = try JSONDecoder().decode(Conversation.self, from: Data(old.utf8))
        XCTAssertEqual(conversation.title, "Ancienne")
        XCTAssertNil(conversation.lockedModel)
        XCTAssertNil(conversation.lockedProvider)
        XCTAssertNil(conversation.pendingTitle)
        XCTAssertEqual(conversation.sessionID, "s9")
    }

    func testNewFieldsSurviveEncodeDecode() throws {
        var conversation = Conversation(title: "T")
        conversation.lockedModel = "claude-opus"
        conversation.lockedProvider = "anthropic"
        conversation.pendingTitle = "Nom local"
        let decoded = try JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(conversation))
        XCTAssertEqual(decoded, conversation)
    }

    // MARK: - Renommer

    func testRenameRemoteSuccessUpdatesLocalAndClearsPending() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in (200, #"{"session":{"id":"s1","title":"Mon nom"}}"#) }
        let error = await SessionActions.rename(id: conversation.id, to: "  Mon nom  ", store: store,
                                                client: client, configuration: provide)
        XCTAssertNil(error)
        XCTAssertEqual(store.conversation(id: conversation.id)?.title, "Mon nom")
        XCTAssertNil(store.conversation(id: conversation.id)?.pendingTitle)
        XCTAssertEqual(json(SessionActionsStub.requests.first?.body)["title"] as? String, "Mon nom")
    }

    func testRenameNetworkFailureKeepsLocalNameAndReportsError() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in (500, #"{"error":"boom"}"#) }
        let error = await SessionActions.rename(id: conversation.id, to: "Nom local", store: store,
                                                client: client, configuration: provide)
        XCTAssertNotNil(error)
        XCTAssertTrue(error?.contains("500") ?? false)
        XCTAssertEqual(store.conversation(id: conversation.id)?.title, "Nom local")
        XCTAssertEqual(store.conversation(id: conversation.id)?.pendingTitle, "Nom local")
        // La synchro suivante ne rend pas l'ancien titre tant que le Mac ne l'a pas recu.
        store.mergeRemoteSessions([remote("s1", count: 3, title: "Titre")])
        XCTAssertEqual(store.conversation(id: conversation.id)?.title, "Nom local")
        // Quand le Mac affiche enfin ce titre, le marqueur disparait.
        store.mergeRemoteSessions([remote("s1", count: 3, title: "Nom local")])
        XCTAssertNil(store.conversation(id: conversation.id)?.pendingTitle)
    }

    func testRenameWithoutRemoteSessionStaysLocalAndMakesNoRequest() async {
        let store = makeStore()
        let conversation = Conversation(title: "Locale")
        store.upsert(conversation)
        let error = await SessionActions.rename(id: conversation.id, to: "Renommee", store: store,
                                                client: client, configuration: provide)
        XCTAssertNil(error)
        XCTAssertEqual(store.conversation(id: conversation.id)?.title, "Renommee")
        XCTAssertTrue(SessionActionsStub.requests.isEmpty)
    }

    func testRenameWithEmptyTitleIsIgnored() async {
        let store = makeStore()
        let conversation = mirrored(store)
        let error = await SessionActions.rename(id: conversation.id, to: "   ", store: store,
                                                client: client, configuration: provide)
        XCTAssertNil(error)
        XCTAssertEqual(store.conversation(id: conversation.id)?.title, "Titre")
        XCTAssertTrue(SessionActionsStub.requests.isEmpty)
    }

    // MARK: - Supprimer

    func testDeleteOnMacRemovesLocallyAndNeverReimports() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in (200, #"{"object":"hermes.session.deleted","id":"s1","deleted":true}"#) }
        let error = await SessionActions.deleteOnMac(id: conversation.id, store: store, client: client, configuration: provide)
        XCTAssertNil(error)
        XCTAssertEqual(SessionActionsStub.requests.first?.request.httpMethod, "DELETE")
        XCTAssertTrue(store.conversations.isEmpty)
        store.mergeRemoteSessions([remote("s1")])
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testDeleteOnMacFailureKeepsConversation() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in
            (409, #"{"error":{"message":"session has an active turn","code":"session_active_turn"}}"#)
        }
        let error = await SessionActions.deleteOnMac(id: conversation.id, store: store, client: client, configuration: provide)
        XCTAssertTrue(error?.contains("409") ?? false)
        XCTAssertEqual(store.conversations.count, 1)
        XCTAssertFalse(store.hiddenSessionIDs.contains("s1"))
    }

    func testDeleteOnMacTreatsAlreadyGoneSessionAsDeleted() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in (404, #"{"error":{"message":"Session not found"}}"#) }
        let error = await SessionActions.deleteOnMac(id: conversation.id, store: store, client: client, configuration: provide)
        XCTAssertNil(error)
        XCTAssertTrue(store.conversations.isEmpty)
    }

    func testLocalDeleteMakesNoRequestAndKeepsHiding() {
        let store = makeStore()
        let conversation = mirrored(store)
        store.delete(ids: [conversation.id])
        XCTAssertTrue(SessionActionsStub.requests.isEmpty)
        store.mergeRemoteSessions([remote("s1")])
        XCTAssertTrue(store.conversations.isEmpty)
    }

    // MARK: - Dupliquer

    func testForkAddsCopyToListWithoutDuplicatesAfterSync() async {
        let store = makeStore()
        let source = mirrored(store)
        SessionActionsStub.handler = { _, _ in
            (201, #"{"object":"hermes.session","session":{"id":"fork1","source":"api_server","title":"Titre fork","started_at":1795400200,"last_active":1795400200,"message_count":3}}"#)
        }
        let result = await SessionActions.fork(id: source.id, store: store, client: client, configuration: provide)
        let copy = try? XCTUnwrap(result.conversation)
        XCTAssertNil(result.error)
        XCTAssertEqual(copy?.sessionID, "fork1")
        XCTAssertEqual(copy?.title, "Titre fork")
        XCTAssertEqual(copy?.needsReload, true)
        XCTAssertEqual(store.conversations.count, 2)
        // La synchro qui liste ensuite les deux sessions n'ajoute rien.
        store.mergeRemoteSessions([remote("s1"), remote("fork1", title: "Titre fork")])
        XCTAssertEqual(store.conversations.count, 2)
        XCTAssertEqual(Set(store.conversations.compactMap(\.sessionID)), ["s1", "fork1"])
        // Le numero de tache est nouveau.
        XCTAssertEqual(Set(store.conversations.compactMap(\.number)).count, 2)
    }

    func testForkAlreadyImportedBySyncIsNotAddedTwice() async {
        let store = makeStore()
        let source = mirrored(store)
        store.mergeRemoteSessions([remote("fork1", title: "Titre fork")])
        SessionActionsStub.handler = { _, _ in
            (201, #"{"session":{"id":"fork1","source":"api_server","title":"Titre fork","started_at":1795400200,"last_active":1795400200,"message_count":3}}"#)
        }
        let result = await SessionActions.fork(id: source.id, store: store, client: client, configuration: provide)
        XCTAssertNil(result.error)
        XCTAssertEqual(store.conversations.filter { $0.sessionID == "fork1" }.count, 1)
        XCTAssertEqual(store.conversations.count, 2)
    }

    func testForkFailureAddsNothing() async {
        let store = makeStore()
        let source = mirrored(store)
        SessionActionsStub.handler = { _, _ in (500, "") }
        let result = await SessionActions.fork(id: source.id, store: store, client: client, configuration: provide)
        XCTAssertNotNil(result.error)
        XCTAssertNil(result.conversation)
        XCTAssertEqual(store.conversations.count, 1)
    }

    // MARK: - Modele

    func testLockModelStoresChoiceAndPersistsIt() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in
            (200, #"{"object":"hermes.session.model_lock","session_id":"s1","runtime":{"provider":"anthropic","model":"claude-opus","model_lock":"accepted"}}"#)
        }
        let error = await SessionActions.lockModel(id: conversation.id, provider: "anthropic", model: "claude-opus",
                                                   store: store, client: client, configuration: provide)
        XCTAssertNil(error)
        XCTAssertEqual(store.conversation(id: conversation.id)?.lockedModel, "claude-opus")
        XCTAssertEqual(store.conversation(id: conversation.id)?.displayModel, "claude-opus")
        store.flush()
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.conversation(id: conversation.id)?.lockedProvider, "anthropic")
    }

    func testLockModelFailureLeavesConversationUnchanged() async {
        let store = makeStore()
        let conversation = mirrored(store)
        SessionActionsStub.handler = { _, _ in (409, #"{"error":{"message":"cannot be routed"}}"#) }
        let error = await SessionActions.lockModel(id: conversation.id, provider: "x", model: "y",
                                                   store: store, client: client, configuration: provide)
        XCTAssertNotNil(error)
        XCTAssertNil(store.conversation(id: conversation.id)?.lockedModel)
    }

    func testMergeKeepsLockedModel() {
        let store = makeStore()
        let conversation = mirrored(store)
        store.setLockedModel(id: conversation.id, provider: "anthropic", model: "claude-opus")
        store.mergeRemoteSessions([remote("s1", count: 5)])
        XCTAssertEqual(store.conversation(id: conversation.id)?.lockedModel, "claude-opus")
    }

    // MARK: - Recherche

    func testSearchMatchesTitleBodyNumberIgnoringCaseAndAccents() {
        var a = Conversation(title: "Résumé du budget", messages: [ChatMessage(role: .user, text: "hello")])
        a.number = 12
        let b = Conversation(title: "Autre", messages: [ChatMessage(role: .assistant, text: "La FACTURE est prête")])
        let c = Conversation(title: "Rien", messages: [])
        let entries = [a, b, c].map(SessionSearch.Entry.init)
        XCTAssertEqual(SessionSearch.matchingIDs(entries, query: "resume"), [a.id])
        XCTAssertEqual(SessionSearch.matchingIDs(entries, query: "facture"), [b.id])
        XCTAssertEqual(SessionSearch.matchingIDs(entries, query: "0012"), [a.id])
        XCTAssertEqual(SessionSearch.matchingIDs(entries, query: "  "), Set([a, b, c].map(\.id)))
        XCTAssertEqual(SessionSearch.matchingIDs(entries, query: "introuvable"), [])
    }

    func testSearchOverLargeHistoryRunsOffMainThread() async {
        let conversations = (0..<2_000).map { i in
            Conversation(title: "Tâche \(i)", messages: [ChatMessage(role: .user, text: String(repeating: "mot \(i) ", count: 50))])
        }
        let entries = conversations.map(SessionSearch.Entry.init)
        let hits = await SessionSearch.search(entries, query: "mot 1999")
        XCTAssertTrue(hits?.contains(conversations[1999].id) ?? false)
    }

    // MARK: - Sauvegardes

    func testHistoryFilesAreExcludedFromBackupAfterWrite() throws {
        let file = directory.appendingPathComponent("conversations.json")
        let store = ConversationStore(fileURL: file, defaults: defaults)
        store.upsert(Conversation(title: "A"))
        store.save(Project(name: "P"))
        store.flush()
        let projects = directory.appendingPathComponent("conversations.projects.json")
        for url in [file, projects] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
            XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true,
                           url.lastPathComponent)
        }
        // Une seconde ecriture (remplacement atomique) garde l'exclusion.
        store.upsert(Conversation(title: "B"))
        store.flush()
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testExistingHistoryFileGetsExcludedAtLaunch() throws {
        let file = directory.appendingPathComponent("conversations.json")
        try Data("[]".utf8).write(to: file)
        XCTAssertNotEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        _ = ConversationStore(fileURL: file, defaults: defaults)
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testCorruptCopiesAreExcludedAndPurgedBeyondThreeMostRecent() throws {
        let file = directory.appendingPathComponent("conversations.json")
        try Data("pas du json".utf8).write(to: file)
        let other = directory.appendingPathComponent("conversations.projects.corrupt-20200101-000000.json")
        try Data("x".utf8).write(to: other)
        var copies: [URL] = []
        for minute in 0..<5 {
            let now = Date(timeIntervalSince1970: 1_795_400_000 + Double(minute) * 60)
            copies.append(try XCTUnwrap(StoreFileIO.backUpCorrupt(file, now: now)))
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("conversations.corrupt-") }.sorted()
        XCTAssertEqual(left, copies.suffix(3).map(\.lastPathComponent))
        XCTAssertEqual(try copies[4].resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // Les copies d'un autre fichier ne sont pas touchees.
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: - Pluriels

    func testMessageCountPlurals() {
        XCTAssertEqual(SessionFormat.messageCount(0), "0 message")
        XCTAssertEqual(SessionFormat.messageCount(1), "1 message")
        XCTAssertEqual(SessionFormat.messageCount(2), "2 messages")
        XCTAssertEqual(SessionFormat.messageCount(53), "53 messages")
    }
}
