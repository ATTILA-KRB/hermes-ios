import XCTest
@testable import HermesClient

@MainActor
final class ConversationStoreTests: XCTestCase {
    private var fileURL: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    /// Compteur de numeros isole : les tests ne touchent pas aux reglages de l'app hote.
    private func makeStore() -> ConversationStore {
        ConversationStore(fileURL: fileURL, defaults: defaults)
    }

    override func setUp() {
        super.setUp()
        fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("conversations-\(UUID().uuidString).json")
        suiteName = "hermes-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: fileURL)
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testRoundTripKeepsMessagesAndTools() {
        var answer = ChatMessage(role: .assistant, text: "Fait.")
        answer.applyToolProgress(ToolProgress(id: "t1", tool: "terminal", status: "completed", message: "ls", raw: ""))
        let conversation = Conversation(title: "Test", messages: [ChatMessage(role: .user, text: "Salut"), answer])

        makeStore().upsert(conversation)
        let reloaded = makeStore()

        XCTAssertEqual(reloaded.conversations.count, 1)
        XCTAssertEqual(reloaded.conversations[0].messages.map(\.text), ["Salut", "Fait."])
        XCTAssertEqual(reloaded.conversations[0].messages[1].tools.first?.key, "t1")
    }

    func testInterruptedStreamIsClosedOnLoad() {
        let streaming = ChatMessage(role: .assistant, text: "", isStreaming: true)
        makeStore().upsert(Conversation(title: "T", messages: [streaming]))
        let reloaded = makeStore().conversations[0].messages[0]
        XCTAssertFalse(reloaded.isStreaming)
        XCTAssertEqual(reloaded.errorText, ConversationStore.interruptedText)
    }

    func testInterruptedStreamKeepsPartialText() {
        let streaming = ChatMessage(role: .assistant, text: "Debut", isStreaming: true)
        makeStore().upsert(Conversation(title: "T", messages: [streaming]))
        let reloaded = makeStore().conversations[0].messages[0]
        XCTAssertEqual(reloaded.text, "Debut")
        XCTAssertFalse(reloaded.isSendableHistory)
    }

    func testUpsertMovesConversationToTop() {
        let store = ConversationStore(fileURL: nil)
        let first = Conversation(title: "A")
        store.upsert(first)
        store.upsert(Conversation(title: "B"))
        // Une vraie modification remonte la conversation (un upsert sans changement ne bouge rien).
        var edited = first
        edited.messages.append(ChatMessage(role: .user, text: "suite"))
        store.upsert(edited)
        XCTAssertEqual(store.conversations.map(\.title), ["A", "B"])
    }

    func testDelete() {
        let store = makeStore()
        let conversation = Conversation(title: "A")
        store.upsert(conversation)
        store.delete(ids: [conversation.id])
        XCTAssertTrue(makeStore().conversations.isEmpty)
    }

    func testTitleUsesFirstUserLine() {
        let messages = [
            ChatMessage(role: .user, text: "  Liste mes fichiers\net autre chose"),
            ChatMessage(role: .assistant, text: "ok"),
        ]
        XCTAssertEqual(Conversation.title(for: messages), "Liste mes fichiers")
        XCTAssertEqual(Conversation.title(for: []), Conversation.untitled)
    }

    // MARK: - Numeros de tache

    func testNumbersAreStableAndNeverReused() {
        let store = makeStore()
        let first = Conversation(title: "A", messages: [ChatMessage(role: .user, text: "a")])
        let second = Conversation(title: "B", messages: [ChatMessage(role: .user, text: "b")])
        XCTAssertEqual(store.nextNumber, 1)
        store.upsert(first)
        store.upsert(second)
        store.upsert(first) // une mise a jour garde le numero
        XCTAssertEqual(store.conversation(id: first.id)?.number, 1)
        XCTAssertEqual(store.conversation(id: second.id)?.number, 2)

        store.delete(ids: [second.id])
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.conversation(id: first.id)?.number, 1)
        XCTAssertEqual(reloaded.nextNumber, 3, "un numero supprime n'est pas reattribue")
    }

    func testLegacyConversationsAreNumberedOldestFirst() throws {
        let old = Conversation(title: "Ancienne", createdAt: Date(timeIntervalSince1970: 100),
                               updatedAt: Date(timeIntervalSince1970: 900))
        let recent = Conversation(title: "Recente", createdAt: Date(timeIntervalSince1970: 200),
                                  updatedAt: Date(timeIntervalSince1970: 300))
        try JSONEncoder().encode([recent, old]).write(to: fileURL)

        let store = makeStore()
        XCTAssertEqual(store.conversation(id: old.id)?.number, 1)
        XCTAssertEqual(store.conversation(id: recent.id)?.number, 2)
        XCTAssertEqual(makeStore().conversation(id: old.id)?.number, 1, "la numerotation est enregistree")
    }

    // MARK: - Etats

    func testAnswerStates() {
        XCTAssertEqual(ChatMessage(role: .assistant, text: "ok").state, .done)
        XCTAssertEqual(ChatMessage(role: .assistant, text: "", isStreaming: true).state, .running)
        XCTAssertEqual(ChatMessage(role: .assistant, text: "", errorText: "Serveur injoignable").state, .failed)
        XCTAssertEqual(ChatMessage(role: .assistant, text: "", errorText: ConversationStore.interruptedText).state,
                       .interrupted)
        XCTAssertEqual(ChatMessage(role: .assistant, text: "debut", wasStopped: true).state, .interrupted)
    }

    func testConversationStateIsTheLastAnswer() {
        let conversation = Conversation(title: "T", messages: [
            ChatMessage(role: .user, text: "1"), ChatMessage(role: .assistant, text: "ok", model: "deep"),
            ChatMessage(role: .user, text: "2"), ChatMessage(role: .assistant, text: "", errorText: "x", model: "codex"),
        ])
        XCTAssertEqual(conversation.state, .failed)
        XCTAssertEqual(conversation.model, "codex")
    }

    func testToolDurationIsMeasuredBetweenEvents() {
        let start = Date(timeIntervalSince1970: 1_000)
        var answer = ChatMessage(role: .assistant, text: "")
        answer.applyToolProgress(ToolProgress(id: "t1", tool: "terminal", status: "running", message: "ls", raw: ""),
                                 at: start)
        XCTAssertEqual(answer.tools[0].state, .running)
        XCTAssertNil(answer.tools[0].seconds)
        answer.applyToolProgress(ToolProgress(id: "t1", tool: "terminal", status: "completed", message: nil, raw: ""),
                                 at: start.addingTimeInterval(2.5))
        XCTAssertEqual(answer.tools[0].state, .done)
        XCTAssertEqual(answer.tools[0].seconds ?? -1, 2.5, accuracy: 0.001)
    }

    func testStoppedTaskCutsOnlyUnfinishedTools() {
        let start = Date(timeIntervalSince1970: 1_000)
        var answer = ChatMessage(role: .assistant, text: "")
        answer.applyToolProgress(ToolProgress(id: "t1", tool: "terminal", status: "completed", message: "ls", raw: ""),
                                 at: start)
        answer.applyToolProgress(ToolProgress(id: "t2", tool: "terminal", status: "running", message: "sleep", raw: ""),
                                 at: start)
        answer.finishTools(at: start.addingTimeInterval(3), cut: true)
        XCTAssertEqual(answer.tools.map(\.state), [.done, .interrupted])
    }

    func testToolClosedOnReloadHasNoDuration() {
        var answer = ChatMessage(role: .assistant, text: "", isStreaming: true)
        answer.applyToolProgress(ToolProgress(id: "t1", tool: "terminal", status: "running", message: "ls", raw: ""))
        makeStore().upsert(Conversation(title: "T", messages: [answer]))
        let tool = makeStore().conversations[0].messages[0].tools[0]
        XCTAssertTrue(tool.isFinished)
        XCTAssertEqual(tool.state, .interrupted, "une etape coupee n'est pas affichee comme terminee")
        XCTAssertNil(tool.seconds, "une duree non mesuree ne s'invente pas")
    }
}
