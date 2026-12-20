import XCTest
@testable import HermesClient

final class Lot3Tests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    // MARK: Kanban

    func testCardsKeepPriority() throws {
        let cards = try ManagementDecoder.cards(from: data(#"{"columns":[{"name":"ready","tasks":[{"id":"t_a1b2c3d4","title":"A","priority":3}]}]}"#))
        XCTAssertEqual(cards.first?.priority, 3)
    }

    func testTaskDetailDecodesCommentsSortedAndLinks() throws {
        let json = #"""
        {"task":{"id":"t_a1b2c3d4","title":"Lot 3","status":"running","assignee":"hermesios","priority":2,"body":"","latest_summary":"ok"},
         "comments":[{"id":2,"author":"qa","body":"B","created_at":200},{"id":1,"author":"main","body":"A","created_at":100}],
         "links":{"parents":["t_00000001"],"children":[]},"events":[{"x":1}]}
        """#
        let detail = try ManagementDecoder.taskDetail(from: data(json))
        XCTAssertEqual(detail.card.assignee, "hermesios")
        XCTAssertNil(detail.body)
        XCTAssertEqual(detail.summary, "ok")
        XCTAssertEqual(detail.comments.map(\.body), ["A", "B"])
        XCTAssertEqual(detail.parents, ["t_00000001"])
        XCTAssertThrowsError(try ManagementDecoder.taskDetail(from: data("{}")))
    }

    func testTaskIDValidationBlocksPathTricks() {
        XCTAssertTrue(ManagementDecoder.isTaskID("t_a1b2c3d4"))
        XCTAssertFalse(ManagementDecoder.isTaskID("t_a1b2c3d4/../x"))
        XCTAssertFalse(ManagementDecoder.isTaskID("T_A1B2C3D4"))
    }

    func testClientFetchesTaskOnWhitelistedReadOnlyRoute() async throws {
        let configuration = ManagementConfiguration(gatewayURL: URL(string: "https://mon-mac.tailnet.ts.net")!, token: "hmc_abc")!
        MgmtStub.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/plugins/kanban/tasks/t_a1b2c3d4")
            XCTAssertEqual(request.httpMethod, "GET")
            return (200, #"{"task":{"id":"t_a1b2c3d4","title":"X","status":"done"},"comments":[]}"#)
        }
        let detail = try await HermesManagementClient(session: MgmtStub.session()).kanbanTask(id: "t_a1b2c3d4", configuration)
        XCTAssertEqual(detail.card.status, "done")
        do {
            _ = try await HermesManagementClient(session: MgmtStub.session()).kanbanTask(id: "../etc", configuration)
            XCTFail("id invalide accepté")
        } catch { XCTAssertEqual(error as? ManagementError, .invalidResponse) }
    }

    // MARK: Outils

    func testTranscriptAttachesArgumentsAndResultToToolCard() throws {
        let json = #"""
        {"data":[
         {"role":"user","content":"liste","timestamp":1},
         {"role":"assistant","content":"","timestamp":2,"tool_calls":[{"id":"c1","function":{"name":"terminal","arguments":"{\"command\":\"ls -la\\nfoo\"}"}}]},
         {"role":"tool","tool_call_id":"c1","content":"total 0","timestamp":3},
         {"role":"assistant","content":"Fait.","timestamp":4}]}
        """#
        let messages = try RemoteSessionDecoder.transcript(from: data(json))
        let tool = try XCTUnwrap(messages.last?.tools.first)
        XCTAssertEqual(tool.tool, "terminal")
        XCTAssertEqual(tool.detail, "ls -la")
        XCTAssertTrue(tool.arguments?.contains("\"command\"") == true)
        XCTAssertEqual(tool.result, "total 0")
        XCTAssertEqual(messages.count, 2)
    }

    func testToolPayloadClipsAndHandlesEmptyArguments() {
        XCTAssertNil(ToolPayload.arguments("{}"))
        XCTAssertNil(ToolPayload.arguments(""))
        XCTAssertEqual(ToolPayload.arguments("pas du json"), "pas du json")
        let long = String(repeating: "x", count: 5_000)
        XCTAssertLessThan(ToolPayload.clip(long).count, 4_010)
    }

    func testOldToolSavesStillDecode() throws {
        let old = #"{"id":"6E1B9F55-0000-0000-0000-000000000000","tool":"terminal","isFinished":true,"isFailed":false}"#
        let tool = try JSONDecoder().decode(ToolActivity.self, from: data(old))
        XCTAssertNil(tool.arguments)
    }

    // MARK: Export

    func testMarkdownExportContainsTurnsAndFencesToolOutput() {
        var answer = ChatMessage(role: .assistant, text: "Fait.")
        var tool = ToolActivity(key: "c1", tool: "terminal", detail: "ls", isFinished: true)
        tool.arguments = "{\n  \"command\": \"ls\"\n}"
        tool.result = "a ``` b"
        answer.tools = [tool]
        let md = ConversationExport.markdown(title: "Test", messages: [ChatMessage(role: .user, text: "Salut"), answer])
        XCTAssertTrue(md.hasPrefix("# Test"))
        XCTAssertTrue(md.contains("## Vous\n\nSalut"))
        XCTAssertTrue(md.contains("## Hermes\n\nFait."))
        XCTAssertTrue(md.contains("````"), "la cloture doit s'allonger quand le resultat contient ```")
        XCTAssertFalse(ConversationExport.markdown(title: "T", messages: [answer], includeTools: false).contains("Outils"))
    }

    func testFileNameIsSafe() {
        XCTAssertEqual(ConversationExport.fileName(for: "a/b:c?"), "a b c.md")
        XCTAssertEqual(ConversationExport.fileName(for: "  ../ "), "Conversation.md")
        XCTAssertLessThanOrEqual(ConversationExport.fileName(for: String(repeating: "é", count: 200)).count, 63)
    }

    func testWriteCreatesReadableFile() throws {
        let url = try ConversationExport.write(title: "Essai", messages: [ChatMessage(role: .user, text: "Hello")])
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.lastPathComponent, "Essai.md")
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("Hello"))
    }

    // MARK: Recherche de sessions

    func testRemoteSessionSearchIgnoresCaseAndAccents() throws {
        let json = #"{"data":[{"id":"a","title":"Déploiement Alpha","started_at":1},{"id":"b","preview":"autre sujet","started_at":2}]}"#
        let sessions = try RemoteSessionDecoder.sessions(from: Data(json.utf8))
        XCTAssertEqual(sessions.filter { $0.matches(query: "deploiement") }.map(\.id), ["a"])
        XCTAssertEqual(sessions.filter { $0.matches(query: "SUJET") }.map(\.id), ["b"])
        XCTAssertEqual(sessions.filter { $0.matches(query: "  ") }.count, 2)
    }
}
