import XCTest
import UIKit
@testable import HermesClient

/// Envoi, suivi, arret et surveillance des executions (lot « cœur »).
@MainActor
final class CoeurRunTests: XCTestCase {
    private let config = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!,
                                             apiKey: "cle-test", model: "m")

    override func setUp() {
        super.setUp()
        CoeurStub.reset()
        RunMonitor.resetPendingStops()
    }

    override func tearDown() {
        RunMonitor.resetPendingStops()
        super.tearDown()
    }

    // MARK: - Aides

    private func makeModel(store: ConversationStore, starter: ((RunStartRequest) async throws -> String)? = nil)
        -> ChatViewModel {
        ChatViewModel(store: store, client: CoeurStub.client(), managementConfiguration: { nil },
                      configuration: { [config] profile in
                          var copy = config
                          copy.profile = profile
                          return copy
                      },
                      starter: starter)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func message(of model: ChatViewModel, store: ConversationStore) -> ChatMessage? {
        store.conversation(id: model.conversationID)?.messages.last(where: { $0.role == .assistant })
    }

    /// Conversation avec une reponse en cours (run connu), prete a etre ouverte.
    private func runningConversation(profile: String? = nil, runID: String = "run_live") -> Conversation {
        let user = ChatMessage(role: .user, text: "Fais ceci")
        let answer = ChatMessage(role: .assistant, text: "", isStreaming: true, model: "m", startedAt: Date(), runID: runID)
        return Conversation(title: "Fais ceci", messages: [user, answer], profile: profile)
    }

    private func jpeg() -> Data {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20), format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }.pngData()!
    }

    // MARK: - 2. Run orphelin

    func testRunIDArrivingAfterConversationSwitchIsRecordedAndStaysResumable() async throws {
        let store = ConversationStore(fileURL: nil)
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        let model = makeModel(store: store) { _ in await stream.first { _ in true } ?? "" }
        model.draft = "Lance"
        model.send()
        let conversationID = model.conversationID
        await waitUntil { store.hasRunBeingStarted }
        XCTAssertTrue(store.hasRunBeingStarted, "pendant l'envoi, la session du Mac ne doit pas etre importee en double")

        // Changement de conversation avant la reponse du Mac (pas un Stop).
        model.newConversation()
        XCTAssertTrue(store.hasRunBeingStarted, "le run en cours de creation n'est pas fige par le changement d'ecran")
        continuation.yield("run_orphan")
        await waitUntil { !store.hasRunBeingStarted }

        let stored = try XCTUnwrap(store.conversation(id: conversationID)?.messages.last)
        XCTAssertEqual(stored.runID, "run_orphan")
        XCTAssertTrue(stored.isStreaming)
        XCTAssertNotEqual(stored.wasStopped, true)
        XCTAssertTrue(stored.isResumable)
        XCTAssertEqual(store.pendingRuns.map(\.runID), ["run_orphan"])
        XCTAssertEqual(store.conversation(id: conversationID)?.sessionID, "run_orphan")
        XCTAssertTrue(CoeurStub.calls("/stop").isEmpty)
    }

    func testStopBeforeRunIDStopsTheRunWhenItArrives() async throws {
        let store = ConversationStore(fileURL: nil)
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        let model = makeModel(store: store) { _ in await stream.first { _ in true } ?? "" }
        model.draft = "Lance"
        model.send()
        await waitUntil { store.hasRunBeingStarted }
        model.stop()
        XCTAssertFalse(model.isSending)
        continuation.yield("run_to_stop")
        await waitUntil { !CoeurStub.calls("/v1/runs/run_to_stop/stop").isEmpty }

        let call = try XCTUnwrap(CoeurStub.calls("/v1/runs/run_to_stop/stop").first)
        XCTAssertEqual(call.request.httpMethod, "POST")
        let stored = try XCTUnwrap(message(of: model, store: store))
        XCTAssertEqual(stored.runID, "run_to_stop")
        XCTAssertFalse(stored.isStreaming)
        XCTAssertEqual(stored.wasStopped, true)
        XCTAssertFalse(store.hasRunBeingStarted)
    }

    func testStartFailureAfterSwitchClosesTheStoredMessage() async throws {
        let store = ConversationStore(fileURL: nil)
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        struct Boom: Error {}
        let model = makeModel(store: store) { _ in
            _ = await stream.first { _ in true }
            throw Boom()
        }
        model.draft = "Lance"
        model.send()
        let conversationID = model.conversationID
        await waitUntil { store.hasRunBeingStarted }
        model.newConversation()
        continuation.yield("fin")
        await waitUntil { !store.hasRunBeingStarted }
        let stored = try XCTUnwrap(store.conversation(id: conversationID)?.messages.last)
        XCTAssertFalse(stored.isStreaming)
        XCTAssertNil(stored.runID)
        XCTAssertNotNil(stored.errorText)
    }

    // MARK: - 3. Reessayer et pieces jointes

    func testRetryResendsTheAttachments() async throws {
        let store = ConversationStore(fileURL: nil)
        struct Boom: Error {}
        var requests: [RunStartRequest] = []
        let model = makeModel(store: store) { request in
            requests.append(request)
            throw Boom()
        }
        model.addImage(jpeg())
        model.draft = "Regarde"
        model.send()
        await waitUntil { model.canRetry }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].imageDataURLs.count, 1)

        model.retry()
        await waitUntil { requests.count == 2 && model.canRetry }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].imageDataURLs, requests[0].imageDataURLs, "les pieces jointes sont renvoyees")
        XCTAssertEqual(model.messages.filter { $0.role == .user }.last?.attachments?.count, 1)
    }

    func testRetryWithLostAttachmentsSaysSoInsteadOfSendingWithout() async throws {
        let store = ConversationStore(fileURL: nil)
        var calls = 0
        let model = makeModel(store: store) { _ in calls += 1; return "run_x" }
        var user = ChatMessage(role: .user, text: "Regarde")
        user.attachments = [ChatAttachment(filename: "a.jpg", kind: .image, size: 10)]
        let failed = ChatMessage(role: .assistant, text: "", errorText: "Echec")
        let conversation = Conversation(title: "Regarde", messages: [user, failed])
        store.upsert(conversation)
        model.open(conversation)
        XCTAssertTrue(model.canRetry)

        model.retry()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(model.attachmentError, ChatViewModel.attachmentsGoneText)
        XCTAssertEqual(model.messages.count, 2, "la conversation n'est pas modifiee")
    }

    // MARK: - 5. 401 en suivi

    func testUnauthorizedWhileFollowingKeepsTheRunResumable() async throws {
        CoeurStub.reset { request, _ in
            request.url?.path.hasSuffix("/events") == true ? .init(status: 401, body: #"{"error":{"message":"no"}}"#) : .init()
        }
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store)
        let conversation = runningConversation()
        store.upsert(conversation)
        model.open(conversation)
        await waitUntil { model.followIssue != nil }

        XCTAssertEqual(model.followIssue, HermesError.unauthorized.errorDescription)
        let last = try XCTUnwrap(model.messages.last)
        XCTAssertTrue(last.isStreaming)
        XCTAssertEqual(last.runID, "run_live")
        XCTAssertNil(last.errorText)
        XCTAssertFalse(model.isSending)
        XCTAssertEqual(store.pendingRuns.map(\.runID), ["run_live"])
    }

    // MARK: - 6. Stop

    func testStopFailureKeepsRunningAndReplaysLater() async throws {
        CoeurStub.reset { request, _ in
            if request.url?.path.hasSuffix("/events") == true { return .init(contentType: "text/event-stream", hang: true) }
            if request.url?.path.hasSuffix("/stop") == true { return .init(status: 500, body: #"{"error":{"message":"boom"}}"#) }
            return .init()
        }
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store)
        let conversation = runningConversation()
        store.upsert(conversation)
        model.open(conversation)
        await waitUntil { !CoeurStub.calls("/events").isEmpty }

        model.stop()
        await waitUntil { model.stopError != nil }
        XCTAssertEqual(model.stopError, ChatViewModel.stopFailedText)
        let last = try XCTUnwrap(model.messages.last)
        XCTAssertTrue(last.isStreaming, "pas « arretee » a tort")
        XCTAssertNotEqual(last.wasStopped, true)
        XCTAssertEqual(RunMonitor.pendingStops, [PendingStop(runID: "run_live", profile: nil)])
        XCTAssertFalse(model.isStopping)

        // Le Mac repond de nouveau : l'arret est rejoue puis oublie.
        CoeurStub.reset { _, _ in .init() }
        await RunMonitor.replayPendingStops(client: CoeurStub.client(), configuration: { [config] _ in config })
        XCTAssertEqual(CoeurStub.calls("/v1/runs/run_live/stop").count, 1)
        XCTAssertTrue(RunMonitor.pendingStops.isEmpty)
    }

    func testStopSuccessMarksTheAnswerStopped() async throws {
        CoeurStub.reset { request, _ in
            request.url?.path.hasSuffix("/events") == true ? .init(contentType: "text/event-stream", hang: true) : .init()
        }
        let store = ConversationStore(fileURL: nil)
        let model = makeModel(store: store)
        let conversation = runningConversation()
        store.upsert(conversation)
        model.open(conversation)
        await waitUntil { !CoeurStub.calls("/events").isEmpty }

        model.stop()
        await waitUntil { model.messages.last?.isStreaming == false }
        let last = try XCTUnwrap(model.messages.last)
        XCTAssertEqual(last.wasStopped, true)
        XCTAssertNil(model.stopError)
        XCTAssertEqual(CoeurStub.calls("/v1/runs/run_live/stop").count, 1)
        XCTAssertTrue(RunMonitor.pendingStops.isEmpty)
    }

    // MARK: - 4. RunMonitor

    private func pendingStore() -> (ConversationStore, [Conversation]) {
        let store = ConversationStore(fileURL: nil)
        // Ordre de traitement : sans cle (bot), cle refusee, reseau en panne, terminee.
        let convs = [("nokey", "run_nokey"), (nil, "run_401"), (nil, "run_net"), (nil, "run_done")].map { profile, runID in
            runningConversation(profile: profile, runID: runID)
        }
        for conv in convs.reversed() { store.upsert(conv) }
        return (store, convs)
    }

    func testRefreshContinuesAfterAnErrorOnOneRun() async throws {
        CoeurStub.reset { request, _ in
            let path = request.url?.path ?? ""
            if path.hasSuffix("run_401") { return .init(status: 401, body: "{}") }
            if path.hasSuffix("run_net") { return .init(status: 502, body: "{}") }
            if path.hasSuffix("run_done") { return .init(body: #"{"status":"completed","output":"Termine"}"#) }
            return .init(body: #"{"status":"running"}"#)
        }
        let (store, convs) = pendingStore()
        XCTAssertEqual(store.pendingRuns.map(\.runID), ["run_nokey", "run_401", "run_net", "run_done"])
        var notified: [UUID] = []
        await RunMonitor.refresh(
            store: store, client: CoeurStub.client(),
            configuration: { [config] profile in
                if profile == "nokey" { throw HermesError.invalidBaseURL }
                return config
            },
            isActive: { false },
            notify: { conversation, _ in notified.append(conversation.id) })

        let done = try XCTUnwrap(store.conversation(id: convs[3].id)?.messages.last)
        XCTAssertFalse(done.isStreaming)
        XCTAssertEqual(done.text, "Termine")
        XCTAssertEqual(notified, [convs[3].id])
        // Les autres restent reprenables.
        XCTAssertEqual(store.pendingRuns.map(\.runID), ["run_nokey", "run_401", "run_net"])
        XCTAssertTrue(CoeurStub.calls("run_nokey").isEmpty)
    }

    func testRefreshSettlesLostRunAndSkipsFollowedMessage() async throws {
        CoeurStub.reset { _, _ in .init(status: 404, body: #"{"error":{"message":"gone"}}"#) }
        let store = ConversationStore(fileURL: nil)
        let followed = runningConversation(runID: "run_followed")
        let lost = runningConversation(runID: "run_lost")
        store.upsert(followed)
        store.upsert(lost)
        await RunMonitor.refresh(store: store, skipping: followed.messages[1].id, client: CoeurStub.client(),
                                 configuration: { [config] _ in config }, isActive: { true }, notify: { _, _ in })
        XCTAssertTrue(CoeurStub.calls("run_followed").isEmpty)
        let settled = try XCTUnwrap(store.conversation(id: lost.id)?.messages.last)
        XCTAssertFalse(settled.isStreaming)
        XCTAssertEqual(settled.errorText, ChatMessage.runLostText)
    }

    func testScheduleRefreshEvenWithoutPendingRunWhenConfigured() throws {
        let store = ConversationStore(fileURL: nil)
        var submitted: [BGAppRefreshTaskRequestProbe] = []
        RunMonitor.scheduleRefresh(store: store, isConfigured: { true },
                                   submit: { submitted.append(.init($0)) })
        XCTAssertEqual(submitted.count, 1)
        XCTAssertEqual(submitted[0].identifier, RunMonitor.refreshID)
        let idle = try XCTUnwrap(submitted[0].delay)
        XCTAssertEqual(idle, RunMonitor.idleInterval, accuracy: 5)

        // Rien a planifier tant que l'app n'est pas configuree.
        submitted = []
        RunMonitor.scheduleRefresh(store: store, isConfigured: { false }, submit: { submitted.append(.init($0)) })
        XCTAssertTrue(submitted.isEmpty)

        // Run en attente : echeance courte, meme sans configuration valide.
        store.upsert(runningConversation())
        RunMonitor.scheduleRefresh(store: store, isConfigured: { false }, submit: { submitted.append(.init($0)) })
        XCTAssertEqual(try XCTUnwrap(submitted.first?.delay), RunMonitor.pendingRunInterval, accuracy: 5)
    }

    func testScheduleRefreshReportsSubmitFailure() {
        struct Refused: Error {}
        var reported: [Error] = []
        RunMonitor.scheduleRefresh(store: ConversationStore(fileURL: nil), isConfigured: { true },
                                   submit: { _ in throw Refused() }, onFailure: { reported.append($0) })
        XCTAssertEqual(reported.count, 1)
        XCTAssertTrue(reported.first is Refused)
    }
}

import BackgroundTasks

/// Ce que le test lit d'une demande `BGAppRefreshTaskRequest`.
struct BGAppRefreshTaskRequestProbe {
    var identifier: String
    var delay: TimeInterval?
    init(_ request: BGAppRefreshTaskRequest) {
        identifier = request.identifier
        delay = request.earliestBeginDate.map { $0.timeIntervalSinceNow }
    }
}
