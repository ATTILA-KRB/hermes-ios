import XCTest
@testable import HermesClient

/// Serveur factice du lot « controle d'un run » : garde chaque requete (methode, chemin, en-tetes, corps).
final class RunControlStub: URLProtocol {
    struct Reply {
        var status = 200
        var body = "{}"
        /// Reponse jamais terminee (flux d'evenements ouvert).
        var hang = false
    }

    nonisolated(unsafe) static var handler: (URLRequest, Data?) -> Reply = { _, _ in Reply() }
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data?)] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping (URLRequest, Data?) -> Reply = { _, _ in Reply() }) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        requests = []
    }

    static func client() -> HermesAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RunControlStub.self]
        return HermesAPIClient(session: URLSession(configuration: configuration))
    }

    static func calls(_ suffix: String) -> [(request: URLRequest, body: Data?)] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.request.url?.path.hasSuffix(suffix) == true }
    }

    static func json(_ data: Data?) -> [String: Any]? {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        Self.lock.lock()
        Self.requests.append((request, body))
        let handler = Self.handler
        Self.lock.unlock()
        let reply = handler(request, body)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if reply.hang {
            // Flux ouvert : le corps part, la reponse ne se termine jamais.
            if reply.body != "{}" { client?.urlProtocol(self, didLoad: Data(reply.body.utf8)) }
            return
        }
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Approbations, questions de l'agent et consignes en cours de run.
@MainActor
final class RunControlTests: XCTestCase {
    private let config = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!,
                                             apiKey: "k", model: "hermes-agent")

    override func setUp() {
        super.setUp()
        RunControlStub.reset()
        RunMonitor.resetNotifiedDecisions()
    }

    // Evenement tel que `_approval_request_event` le construit (api_server.py l.90-102) :
    // donnees de la demande, puis enveloppe `_run_event`, puis `choices`.
    private let legacyApproval = """
    {"command":"rm -rf /tmp/demo","pattern_key":"recursive delete","pattern_keys":["recursive delete"],\
    "description":"recursive delete","allow_permanent":true,"allow_session":true,"request_id":"3f9a2c",\
    "event":"approval.request","run_id":"run_1","timestamp":1795400000.5,"choices":["once","session","always","deny"],"seq":7}
    """

    private func decode(_ name: String?, _ data: String) -> (seq: Int?, event: RunEvent?, date: Date?) {
        RunEventDecoder.decode(SSEEvent(event: name, data: data, id: nil))
    }

    private func streaming(runID: String = "run_1") -> ChatMessage {
        ChatMessage(role: .assistant, text: "", isStreaming: true, model: "m", startedAt: Date(), runID: runID)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: - Decodage des evenements

    func testDecodesApprovalRequestFromServerEvent() throws {
        let decoded = decode(nil, legacyApproval)
        XCTAssertEqual(decoded.seq, 7)
        guard case let .controlRequest(control) = try XCTUnwrap(decoded.event) else { return XCTFail("approval.request attendu") }
        XCTAssertEqual(control.kind, .approval)
        XCTAssertEqual(control.requestID, "3f9a2c")
        XCTAssertEqual(control.command, "rm -rf /tmp/demo")
        XCTAssertEqual(control.detail, "recursive delete")
        XCTAssertEqual(control.approvalOptions, ["once", "session", "always", "deny"])
        XCTAssertNil(control.generation)
    }

    func testApprovalChoicesAreLimitedToWhatTheServerAllows() throws {
        // `smart_denied` ou `allow_session: false` : le serveur n'annonce que once/deny.
        let json = #"{"event":"approval.request","run_id":"r","command":"c","request_id":"x","choices":["once","deny"]}"#
        guard case let .controlRequest(control)? = decode(nil, json).event else { return XCTFail() }
        XCTAssertEqual(control.approvalOptions, ["once", "deny"])
        // Choix inconnu ignore, jamais propose.
        let odd = #"{"event":"approval.request","choices":["once","yolo"]}"#
        guard case let .controlRequest(other)? = decode(nil, odd).event else { return XCTFail() }
        XCTAssertEqual(other.approvalOptions, ["once"])
        // Aucun choix annonce : minimum sur.
        guard case let .controlRequest(none)? = decode(nil, #"{"event":"approval.request"}"#).event else { return XCTFail() }
        XCTAssertEqual(none.approvalOptions, ["once", "deny"])
    }

    func testDecodesAuthorityPromptsFromSessionControls() throws {
        // session_pending_controls.py l.27-31 et l.38-44 : `prompt_id`, `execution_generation`, pas de champ `event`.
        let approval = #"{"kind":"approval","prompt_id":"p1","execution_generation":4,"command":"ls","description":"d","choices":["once","deny","session"]}"#
        guard case let .controlRequest(a)? = decode("approval.request", approval).event else { return XCTFail() }
        XCTAssertEqual(a.requestID, "p1")
        XCTAssertEqual(a.generation, 4)
        XCTAssertEqual(a.approvalOptions, ["once", "session", "deny"])

        let clarify = #"{"kind":"clarify","prompt_id":"c1","execution_generation":4,"question":"Quel dossier ?","choices":["a","b"],"multi_select":false}"#
        guard case let .controlRequest(c)? = decode("clarify.request", clarify).event else { return XCTFail() }
        XCTAssertEqual(c.kind, .clarify)
        XCTAssertEqual(c.question, "Quel dossier ?")
        XCTAssertEqual(c.choices, ["a", "b"])
        XCTAssertEqual(c.requestID, "c1")
    }

    func testDecodesSettledAndRespondedEvents() throws {
        guard case let .controlSettled(id, choice)? = decode(nil, #"{"event":"approval.responded","run_id":"r","choice":"once","request_id":"3f9a2c","resolved":1}"#).event
        else { return XCTFail() }
        XCTAssertEqual(id, "3f9a2c")
        XCTAssertEqual(choice, "once")
        guard case let .controlSettled(other, none)? = decode("clarify.settled", #"{"prompt_id":"c1","execution_generation":2}"#).event
        else { return XCTFail() }
        XCTAssertEqual(other, "c1")
        XCTAssertNil(none)
    }

    func testStatusReadsWaitingForApproval() throws {
        // `_set_run_status(..., "waiting_for_approval", approval=event)` : le statut porte l'evenement.
        let status = #"{"object":"hermes.run","run_id":"run_1","status":"waiting_for_approval","approval":{"command":"ls","request_id":"abc","choices":["once","deny"],"event":"approval.request"}}"#
        let outcome = try RunEventDecoder.status(from: Data(status.utf8))
        XCTAssertFalse(outcome.isTerminal)
        XCTAssertEqual(outcome.pending?.requestID, "abc")
        XCTAssertEqual(outcome.pending?.command, "ls")

        let controls = #"{"run_id":"r","status":"waiting_for_approval","pending_controls":[{"kind":"approval","prompt_id":"p9","execution_generation":1,"command":"x","choices":["once","deny"]}]}"#
        XCTAssertEqual(try RunEventDecoder.status(from: Data(controls.utf8)).pending?.requestID, "p9")

        // Statut seul : demande anonyme, resolue dans l'ordre par le serveur.
        let anonymous = try RunEventDecoder.status(from: Data(#"{"status":"waiting_for_approval"}"#.utf8))
        XCTAssertEqual(anonymous.pending?.kind, .approval)
        XCTAssertNil(anonymous.pending?.requestID)

        XCTAssertNil(try RunEventDecoder.status(from: Data(#"{"status":"running"}"#.utf8)).pending)
    }

    // MARK: - Machine d'etats du message

    func testMessageStateMachine() throws {
        var message = streaming()
        guard case let .controlRequest(control)? = decode(nil, legacyApproval).event else { return XCTFail() }
        message.apply(.controlRequest(control), seq: 7)
        XCTAssertTrue(message.isAwaitingDecision)
        XCTAssertEqual(message.state, .running)
        XCTAssertEqual(message.lastSeq, 7)

        // Reponse locale : l'encart se fige en resume.
        message.resolveControl(ControlSummary.approval("once"), requestID: "3f9a2c")
        XCTAssertNil(message.pendingControl)
        XCTAssertEqual(message.controlLog?.map(\.text), ["Autorisé une fois"])

        // L'evenement `approval.responded` arrive apres : pas de doublon.
        message.apply(.controlSettled(requestID: "3f9a2c", choice: "once"), seq: 8)
        XCTAssertEqual(message.controlLog?.count, 1)
    }

    func testSettledElsewhereFreezesTheCardAndOtherIDsAreIgnored() {
        var message = streaming()
        message.apply(.controlRequest(PendingControl(kind: .approval, requestID: "a", choices: ["once", "deny"])), seq: nil)
        message.apply(.controlSettled(requestID: "autre", choice: "deny"), seq: nil)
        XCTAssertTrue(message.isAwaitingDecision, "un autre identifiant ne regle pas cette demande")
        message.apply(.controlSettled(requestID: "a", choice: "deny"), seq: nil)
        XCTAssertFalse(message.isAwaitingDecision)
        XCTAssertEqual(message.controlLog, [ControlRecord(text: "Refusé", denied: true)])
    }

    func testRequestOnFinishedMessageIsIgnoredAndSettleClearsPending() {
        var done = ChatMessage(role: .assistant, text: "ok")
        done.apply(.controlRequest(PendingControl(kind: .approval)), seq: nil)
        XCTAssertNil(done.pendingControl)

        var running = streaming()
        running.apply(.controlRequest(PendingControl(kind: .clarify, question: "?")), seq: nil)
        running.settle(RunOutcome(status: "cancelled"), at: Date())
        XCTAssertNil(running.pendingControl)
        XCTAssertFalse(running.isAwaitingDecision)
    }

    func testRunningMessageWithRunIDIsNeverMarkedInterruptedByPendingControl() {
        var message = streaming()
        message.apply(.controlRequest(PendingControl(kind: .approval)), seq: nil)
        XCTAssertNotEqual(message.state, .interrupted)
        XCTAssertTrue(message.isResumable)
    }

    func testLiveStatusRestoresAndClearsThePendingCard() throws {
        var message = streaming()
        let waiting = try RunEventDecoder.status(from: Data(#"{"status":"waiting_for_approval","approval":{"request_id":"z","command":"ls"}}"#.utf8))
        message.applyLiveStatus(waiting)
        XCTAssertEqual(message.pendingControl?.requestID, "z")
        message.applyLiveStatus(RunOutcome(status: "running"))
        XCTAssertNil(message.pendingControl)
        // Un statut terminal ne passe pas par ici.
        message.applyLiveStatus(RunOutcome(status: "completed", pending: PendingControl(kind: .approval)))
        XCTAssertNil(message.pendingControl)
    }

    // MARK: - Ancien format persiste

    func testOldPersistedMessageDecodesWithoutControlFields() throws {
        let old = #"{"id":"6C2B3A6E-0000-4000-8000-000000000001","role":"assistant","text":"Salut","tools":[],"isStreaming":true,"runID":"run_old","lastSeq":3}"#
        let message = try JSONDecoder().decode(ChatMessage.self, from: Data(old.utf8))
        XCTAssertNil(message.pendingControl)
        XCTAssertNil(message.controlLog)
        XCTAssertNil(message.steers)
        XCTAssertEqual(message.runID, "run_old")
    }

    func testPendingControlSurvivesPersistenceAndToleratesMissingKeys() throws {
        var message = streaming()
        message.apply(.controlRequest(PendingControl(kind: .approval, requestID: "r", generation: 2, command: "ls",
                                                     detail: "d", choices: ["once", "deny"])), seq: nil)
        message.steers = ["Plus court"]
        message.controlLog = [ControlSummary.approval("session")]
        let reloaded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(reloaded, message)
        // Un `pendingControl` incomplet ne fait pas echouer le decodage.
        let sparse = #"{"id":"6C2B3A6E-0000-4000-8000-000000000002","role":"assistant","text":"","tools":[],"isStreaming":false,"pendingControl":{"kind":"clarify"}}"#
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: Data(sparse.utf8))
        XCTAssertEqual(decoded.pendingControl?.kind, .clarify)
        XCTAssertEqual(decoded.pendingControl?.choices, [])
    }

    // MARK: - Endpoints

    func testApprovalRequestMethodPathHeadersAndBody() async throws {
        RunControlStub.reset { _, _ in .init(body: #"{"object":"hermes.run.approval_response","run_id":"run_1","choice":"once","request_id":"3f9a2c","resolved":1}"#) }
        try await RunControlStub.client().respondToApproval(runID: "run_1", choice: "once", requestID: "3f9a2c",
                                                            generation: nil, configuration: config)
        let call = try XCTUnwrap(RunControlStub.calls("/approval").first)
        XCTAssertEqual(call.request.httpMethod, "POST")
        XCTAssertEqual(call.request.url?.path, "/v1/runs/run_1/approval")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(String(decoding: try XCTUnwrap(call.body), as: UTF8.self), #"{"choice":"once","request_id":"3f9a2c"}"#)
    }

    func testApprovalBodyWithoutRequestIDAndWithGeneration() async throws {
        let client = RunControlStub.client()
        try await client.respondToApproval(runID: "run_1", choice: "session", requestID: nil, generation: nil, configuration: config)
        try await client.respondToApproval(runID: "run_1", choice: "deny", requestID: "p1", generation: 3, configuration: config)
        let bodies = RunControlStub.calls("/approval").map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        XCTAssertEqual(bodies, [#"{"choice":"session"}"#,
                                #"{"choice":"deny","execution_generation":3,"request_id":"p1"}"#])
    }

    func testClarifyAndSteerEndpointsOnABot() async throws {
        var bot = config
        bot.profile = "main"
        let client = RunControlStub.client()
        try await client.answerClarification(runID: "run_1", answer: "dossier A", requestID: "c1", generation: 4, configuration: bot)
        try await client.steerRun(runID: "run_1", text: "Plus court", configuration: bot)
        let clarify = try XCTUnwrap(RunControlStub.calls("/clarify").first)
        XCTAssertEqual(clarify.request.httpMethod, "POST")
        XCTAssertEqual(clarify.request.url?.path, "/p/main/v1/runs/run_1/clarify")
        XCTAssertEqual(String(decoding: try XCTUnwrap(clarify.body), as: UTF8.self),
                       #"{"answer":"dossier A","execution_generation":4,"request_id":"c1"}"#)
        let steer = try XCTUnwrap(RunControlStub.calls("/steer").first)
        XCTAssertEqual(steer.request.httpMethod, "POST")
        XCTAssertEqual(steer.request.url?.path, "/p/main/v1/runs/run_1/steer")
        XCTAssertEqual(steer.request.value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertEqual(String(decoding: try XCTUnwrap(steer.body), as: UTF8.self), #"{"input":"Plus court"}"#)
    }

    func testControlErrorsAreReadableAndClassified() async {
        let client = RunControlStub.client()
        func failure(_ status: Int, _ code: String, steer: Bool = false) async -> RunControlError? {
            RunControlStub.reset { _, _ in .init(status: status, body: #"{"error":{"message":"m","type":"t","param":null,"code":"\#(code)"}}"#) }
            do {
                if steer { try await client.steerRun(runID: "r", text: "x", configuration: config) }
                else { try await client.respondToApproval(runID: "r", choice: "once", requestID: nil, generation: nil, configuration: config) }
            } catch { return error as? RunControlError }
            return nil
        }
        let already = await failure(409, "approval_not_pending")
        XCTAssertEqual(already?.code, "approval_not_pending")
        XCTAssertEqual(already?.isSettled, true)
        XCTAssertEqual(already?.errorDescription, "Cette demande a déjà reçu une réponse ou n’est plus en attente.")

        let gone = await failure(404, "not_found")
        XCTAssertEqual(gone?.isSettled, true)
        XCTAssertEqual(gone?.errorDescription, "Cette exécution est terminée : il n’y a plus rien à décider.")

        let refused = await failure(409, "run_not_accepting_steer", steer: true)
        XCTAssertEqual(refused?.isSettled, false)
        XCTAssertEqual(refused?.errorDescription, "L’agent n’accepte pas de consigne pour le moment (réponse terminée ou en pause).")
    }

    func testUnauthorizedStaysAnAuthorizationError() async {
        RunControlStub.reset { _, _ in .init(status: 401, body: "{}") }
        do {
            try await RunControlStub.client().steerRun(runID: "r", text: "x", configuration: config)
            XCTFail("401 attendu")
        } catch {
            XCTAssertEqual(error as? HermesError, .unauthorized)
        }
    }

    // MARK: - Ecran de chat (ChatViewModel)

    private func makeModel(store: ConversationStore, steer: Bool) -> ChatViewModel {
        ChatViewModel(store: store, client: RunControlStub.client(), managementConfiguration: { nil },
                      configuration: { [config] profile in var copy = config; copy.profile = profile; return copy },
                      capabilities: { _ in ServerCapabilities(platform: "hermes-agent", model: "m",
                                                              features: ["run_steer": steer]) })
    }

    private func openRunning(_ model: ChatViewModel, store: ConversationStore,
                             pending: PendingControl? = nil) async -> Conversation {
        var answer = streaming(runID: "run_live")
        answer.pendingControl = pending
        let conversation = Conversation(title: "T", messages: [ChatMessage(role: .user, text: "Fais ceci"), answer])
        store.upsert(conversation)
        model.open(conversation)
        await waitUntil { model.isSending }
        return conversation
    }

    /// Le flux d'evenements reste ouvert : l'ecran suit un run vivant.
    private func liveHandler(extra: @escaping (URLRequest, Data?) -> RunControlStub.Reply? = { _, _ in nil }) {
        RunControlStub.reset { request, body in
            if let reply = extra(request, body) { return reply }
            if request.url?.path.hasSuffix("/events") == true { return .init(hang: true) }
            return .init()
        }
    }

    func testApprovalAnswerFreezesTheCardInTheThread() async throws {
        liveHandler()
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: false)
        let control = PendingControl(kind: .approval, requestID: "3f9a2c", command: "ls", choices: ["once", "deny"])
        let conversation = await openRunning(model, store: store, pending: control)
        let id = try XCTUnwrap(model.messages.last?.id)
        XCTAssertTrue(model.messages.last?.isAwaitingDecision == true)

        model.respondToApproval(messageID: id, choice: "once")
        await waitUntil { model.messages.last?.pendingControl == nil }

        XCTAssertEqual(RunControlStub.calls("/approval").count, 1)
        XCTAssertEqual(RunControlStub.json(RunControlStub.calls("/approval").first?.body)?["request_id"] as? String, "3f9a2c")
        XCTAssertEqual(model.messages.last?.controlLog?.map(\.text), ["Autorisé une fois"])
        XCTAssertNil(model.controlErrors[id])
        XCTAssertEqual(store.conversation(id: conversation.id)?.messages.last?.controlLog?.map(\.text), ["Autorisé une fois"],
                       "le resume est sauvegarde")
        model.newConversation()
    }

    func testApprovalAlreadyAnsweredElsewhereSaysSoAndFreezes() async throws {
        liveHandler { request, _ in
            request.url?.path.hasSuffix("/approval") == true
                ? .init(status: 409, body: #"{"error":{"message":"approval_not_pending","code":"approval_not_pending"}}"#) : nil
        }
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: false)
        _ = await openRunning(model, store: store, pending: PendingControl(kind: .approval, requestID: "a", choices: ["once", "deny"]))
        let id = try XCTUnwrap(model.messages.last?.id)
        model.respondToApproval(messageID: id, choice: "deny")
        await waitUntil { model.controlErrors[id] != nil }
        XCTAssertEqual(model.controlErrors[id], "Cette demande a déjà reçu une réponse ou n’est plus en attente.")
        XCTAssertNil(model.messages.last?.pendingControl)
        XCTAssertEqual(model.messages.last?.controlLog?.map(\.text), ["Traité sur le Mac"])
        model.newConversation()
    }

    func testClarificationAnswerSendsGenerationAndAnswer() async throws {
        liveHandler()
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: false)
        _ = await openRunning(model, store: store,
                              pending: PendingControl(kind: .clarify, requestID: "c1", generation: 5, question: "Quel dossier ?"))
        let id = try XCTUnwrap(model.messages.last?.id)
        model.answerClarification(messageID: id, answer: "Documents")
        await waitUntil { model.messages.last?.pendingControl == nil }
        let body = RunControlStub.json(RunControlStub.calls("/clarify").first?.body)
        XCTAssertEqual(body?["answer"] as? String, "Documents")
        XCTAssertEqual(body?["execution_generation"] as? Int, 5)
        XCTAssertEqual(model.messages.last?.controlLog?.first?.text, "Réponse envoyée : « Documents »")
        model.newConversation()
    }

    func testSteerIsSentAndShownInTheThread() async throws {
        liveHandler()
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: true)
        _ = await openRunning(model, store: store)
        XCTAssertTrue(model.canSteer)
        model.draft = "  Réponds en une phrase  "
        model.sendSteer()
        await waitUntil { model.messages.last?.steers != nil }
        XCTAssertEqual(model.messages.last?.steers, ["Réponds en une phrase"])
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(String(decoding: RunControlStub.calls("/steer").first?.body ?? Data(), as: UTF8.self),
                       #"{"input":"Réponds en une phrase"}"#)
        model.newConversation()
    }

    func testSteerRefusedKeepsTheDraftAndExplains() async throws {
        liveHandler { request, _ in
            request.url?.path.hasSuffix("/steer") == true
                ? .init(status: 409, body: #"{"error":{"message":"Run is not currently accepting steer input: run_live","code":"run_not_accepting_steer"}}"#) : nil
        }
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: true)
        _ = await openRunning(model, store: store)
        model.draft = "Stop au détail"
        model.sendSteer()
        await waitUntil { model.steerError != nil }
        XCTAssertEqual(model.steerError, "L’agent n’accepte pas de consigne pour le moment (réponse terminée ou en pause).")
        XCTAssertEqual(model.draft, "Stop au détail")
        XCTAssertNil(model.messages.last?.steers)
        model.newConversation()
    }

    func testSteerIsHiddenWithoutTheCapability() async throws {
        liveHandler()
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: false)
        _ = await openRunning(model, store: store)
        XCTAssertFalse(model.canSteer)
        model.draft = "x"
        model.sendSteer()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(RunControlStub.calls("/steer").isEmpty)
        model.newConversation()
    }

    func testLiveEventStreamPutsTheCardOnTheMessage() async throws {
        let sse = "id: 7\ndata: \(legacyApproval)\n\n"
        RunControlStub.reset { request, _ in
            request.url?.path.hasSuffix("/events") == true ? .init(body: sse, hang: true) : .init()
        }
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store, steer: false)
        _ = await openRunning(model, store: store)
        await waitUntil { model.messages.last?.pendingControl != nil }
        XCTAssertEqual(model.messages.last?.pendingControl?.requestID, "3f9a2c")
        XCTAssertEqual(model.messages.last?.lastSeq, 7)
        model.newConversation()
    }

    // MARK: - Arriere-plan (RunMonitor)

    private func monitorStore() -> (ConversationStore, Conversation) {
        let store = ConversationStore(fileURL: nil)
        var answer = streaming(runID: "run_bg")
        answer.text = ""
        let conversation = Conversation(title: "Sauvegarde", messages: [ChatMessage(role: .user, text: "Fais"), answer])
        store.upsert(conversation)
        return (store, conversation)
    }

    func testMonitorNotifiesOncePerPendingDecisionAndKeepsTheCard() async throws {
        RunControlStub.reset { _, _ in
            .init(body: #"{"status":"waiting_for_approval","approval":{"request_id":"r1","command":"rm -rf /secret","choices":["once","deny"]}}"#)
        }
        let (store, conversation) = monitorStore()
        var notified = 0
        for _ in 0..<2 {
            await RunMonitor.refresh(store: store, client: RunControlStub.client(), configuration: { [config] _ in config },
                                     isActive: { false }, notify: { _, _ in XCTFail("pas une fin de run") },
                                     notifyDecision: { _, _ in notified += 1 })
        }
        XCTAssertEqual(notified, 1, "une notification par demande")
        let stored = try XCTUnwrap(store.conversation(id: conversation.id)?.messages.last)
        XCTAssertTrue(stored.isStreaming)
        XCTAssertEqual(stored.pendingControl?.requestID, "r1")
    }

    func testMonitorDoesNotNotifyWhileTheAppIsActive() async {
        RunControlStub.reset { _, _ in .init(body: #"{"status":"waiting_for_approval","approval":{"request_id":"r2"}}"#) }
        let (store, _) = monitorStore()
        var notified = 0
        await RunMonitor.refresh(store: store, client: RunControlStub.client(), configuration: { [config] _ in config },
                                 isActive: { true }, notify: { _, _ in }, notifyDecision: { _, _ in notified += 1 })
        XCTAssertEqual(notified, 0)
    }

    func testDecisionNotificationNeverCarriesTheCommand() {
        let conversation = Conversation(title: "rm -rf /secret", messages: [])
        let content = RunNotifier.awaitingDecisionContent(conversation: conversation)
        XCTAssertEqual(content.title, "Hermes attend ta décision")
        XCTAssertFalse(content.body.contains("rm"))
        XCTAssertFalse(content.title.contains("secret"))
        XCTAssertEqual(content.userInfo["conversationID"] as? String, conversation.id.uuidString)
    }
}
