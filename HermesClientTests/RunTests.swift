import XCTest
@testable import HermesClient

/// Executions `/v1/runs` : decodage du flux reel, reprise, issue, projets.
@MainActor
final class RunTests: XCTestCase {
    // Flux capture sur le gateway Hermes (nov. 2026), tronque.
    private let recorded = """
    : open

    id: 0
    data: {"event": "tool.started", "run_id": "run_1", "timestamp": 1.0, "tool": "terminal", "preview": "pwd", "tool_call_id": "toolu_1", "seq": 0}

    id: 1
    data: {"event": "tool.completed", "run_id": "run_1", "timestamp": 1.1, "tool": "terminal", "duration": 0, "error": false, "tool_call_id": "toolu_1", "preview": "", "seq": 1}

    id: 2
    data: {"event": "message.delta", "run_id": "run_1", "timestamp": 2.0, "delta": "\\n\\npong. p", "seq": 2}

    id: 3
    data: {"event": "message.delta", "run_id": "run_1", "timestamp": 2.1, "delta": "wd renvoie /Users/alice.", "seq": 3}

    id: 4
    data: {"event": "run.completed", "run_id": "run_1", "timestamp": 2.2, "output": "pong. pwd renvoie /Users/alice.", "seq": 4}

    : stream closed

    """

    private func events(_ text: String) -> [(Int?, RunEvent)] {
        var parser = SSEParser()
        var out: [(Int?, RunEvent)] = []
        for line in text.components(separatedBy: "\n") {
            if let event = parser.parse(line: line) {
                let decoded = RunEventDecoder.decode(event)
                if let item = decoded.event { out.append((decoded.seq, item)) }
                XCTAssertNotNil(decoded.date)
            }
        }
        return out
    }

    func testRecordedRunStreamBuildsAnswer() {
        var message = ChatMessage(role: .assistant, text: "", isStreaming: true, startedAt: Date())
        message.runID = "run_1"
        let decoded = events(recorded)
        XCTAssertEqual(decoded.count, 5)
        for (seq, event) in decoded { message.apply(event, seq: seq) }

        XCTAssertFalse(message.isStreaming)
        XCTAssertEqual(message.state, .done)
        XCTAssertEqual(message.lastSeq, 4)
        XCTAssertEqual(message.text, "pong. pwd renvoie /Users/alice.")
        XCTAssertEqual(message.tools.count, 1)
        XCTAssertEqual(message.tools[0].tool, "terminal")
        XCTAssertEqual(message.tools[0].detail, "pwd")
        XCTAssertEqual(message.tools[0].state, .done)
        XCTAssertNotNil(message.seconds)
    }

    func testOutputReplacesMissingDeltas() {
        // Flux expire sur le Mac : seul le statut final est connu.
        var message = ChatMessage(role: .assistant, text: "", isStreaming: true)
        message.runID = "run_1"
        message.settle(RunOutcome(status: "completed", output: "Résultat final"), at: nil)
        XCTAssertEqual(message.text, "Résultat final")
        XCTAssertEqual(message.state, .done)
        XCTAssertNil(message.seconds)
    }

    func testFailedAndCancelledOutcomes() {
        var failed = ChatMessage(role: .assistant, text: "", isStreaming: true)
        failed.settle(RunOutcome(status: "failed", error: "quota"), at: Date())
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.errorText, "quota")

        var cancelled = ChatMessage(role: .assistant, text: "", isStreaming: true)
        cancelled.applyToolProgress(ToolProgress(id: "t", tool: "terminal", status: "running", message: nil, raw: ""))
        cancelled.settle(RunOutcome(status: "cancelled"), at: Date())
        XCTAssertEqual(cancelled.state, .interrupted)
        XCTAssertEqual(cancelled.tools[0].state, .interrupted)
    }

    func testRunStatusDecoding() throws {
        let data = Data(#"{"object":"hermes.run","run_id":"run_1","status":"completed","output":"ok"}"#.utf8)
        XCTAssertEqual(try RunEventDecoder.status(from: data), RunOutcome(status: "completed", output: "ok"))
        let running = Data(#"{"run_id":"run_1","status":"running"}"#.utf8)
        XCTAssertFalse(try RunEventDecoder.status(from: running).isTerminal)
        let failed = Data(#"{"status":"failed","error":{"message":"boom"}}"#.utf8)
        XCTAssertEqual(try RunEventDecoder.status(from: failed).error, "boom")
    }

    func testTruncatedReplayIsRecognised() {
        let decoded = RunEventDecoder.decode(SSEEvent(event: nil, data: #"{"event":"replay.truncated","oldest_retained_seq":7}"#))
        XCTAssertEqual(decoded.event, .truncated)
    }

    // MARK: - Magasin

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("runs-\(UUID().uuidString).json")
    }

    func testRemoteRunSurvivesRelaunchAndSettles() {
        let url = tempURL()
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var answer = ChatMessage(role: .assistant, text: "partiel", isStreaming: true)
        answer.runID = "run_9"
        answer.lastSeq = 3
        let conversation = Conversation(title: "T", messages: [ChatMessage(role: .user, text: "Q"), answer])
        ConversationStore(fileURL: url, defaults: defaults).upsert(conversation)

        let reloaded = ConversationStore(fileURL: url, defaults: defaults)
        // Une execution distante n'est pas declaree interrompue au rechargement.
        XCTAssertTrue(reloaded.conversations[0].messages[1].isStreaming)
        XCTAssertEqual(reloaded.pendingRuns.map(\.runID), ["run_9"])

        reloaded.settle(conversationID: conversation.id, messageID: answer.id,
                        outcome: RunOutcome(status: "completed", output: "fini"))
        XCTAssertTrue(reloaded.pendingRuns.isEmpty)
        XCTAssertEqual(ConversationStore(fileURL: url, defaults: defaults).conversations[0].messages[1].text, "fini")
    }

    func testProjectsPersistAndDeletionKeepsTasks() {
        let url = tempURL()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("projects.json"))
        }
        let store = ConversationStore(fileURL: url, defaults: defaults)
        let alpha = Project(name: "Alpha", path: " /Users/alice/Documents/Alpha ")
        store.save(alpha)
        store.save(Project(name: "Beta"))
        var task = Conversation(title: "Build", messages: [ChatMessage(role: .user, text: "Build")])
        task.projectID = alpha.id
        store.upsert(task)

        let reloaded = ConversationStore(fileURL: url, defaults: defaults)
        XCTAssertEqual(reloaded.projects.map(\.name), ["Alpha", "Beta"])
        XCTAssertEqual(reloaded.project(id: alpha.id)?.path, "/Users/alice/Documents/Alpha")
        XCTAssertEqual(reloaded.conversations(in: alpha.id).map(\.id), [task.id])

        reloaded.deleteProject(id: alpha.id)
        let after = ConversationStore(fileURL: url, defaults: defaults)
        XCTAssertEqual(after.projects.map(\.name), ["Beta"])
        XCTAssertEqual(after.conversations.count, 1)
        XCTAssertNil(after.conversations[0].projectID)
    }

    func testImportSkipsExistingProjects() {
        let store = ConversationStore(fileURL: nil)
        store.save(Project(name: "Alpha", path: "/Users/alice/Documents/Alpha"))
        let added = store.importProjects([
            Project(name: "Alpha bis", path: "/Users/alice/Documents/Alpha"),
            Project(name: "alpha"),
            Project(name: "Gamma", path: "/Users/alice/Documents/Gamma"),
        ])
        XCTAssertEqual(added, 1)
        XCTAssertEqual(store.projects.map(\.name), ["Alpha", "Gamma"])
    }

    func testProjectInstructionsNameFolder() {
        XCTAssertFalse(Project(name: "Libre").instructions.contains("Dossier"))
        let text = Project(name: "Alpha", path: "/Users/alice/Documents/Alpha").instructions
        XCTAssertTrue(text.contains("« Alpha »"))
        XCTAssertTrue(text.contains("/Users/alice/Documents/Alpha"))
        XCTAssertEqual(Project.suggestedName(for: "/Users/alice/Documents/Alpha/"), "Alpha")
    }
}
