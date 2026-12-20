import XCTest
@testable import HermesClient

final class HermesEventDecoderTests: XCTestCase {
    private func decode(_ data: String, event: String? = nil) -> [HermesStreamEvent] {
        HermesEventDecoder.decode(SSEEvent(event: event, data: data, id: nil))
    }

    func testTextDelta() {
        let data = #"{"choices":[{"index":0,"delta":{"content":"Bonjour"},"finish_reason":null}]}"#
        XCTAssertEqual(decode(data), [.textDelta("Bonjour")])
    }

    func testFinishReason() {
        let data = #"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#
        XCTAssertEqual(decode(data), [.finished(reason: "stop")])
    }

    func testDone() {
        XCTAssertEqual(decode("[DONE]"), [.done])
    }

    func testToolProgressByEventName() {
        let data = #"{"tool":"terminal","emoji":"💻","label":"ls -la"}"#
        guard case let .toolProgress(progress)? = decode(data, event: "hermes.tool.progress").first else {
            return XCTFail("evenement outil attendu")
        }
        XCTAssertEqual(progress.tool, "terminal")
        XCTAssertEqual(progress.message, "💻 ls -la")
    }

    func testToolProgressByTypeField() {
        let data = #"{"type":"hermes.tool.progress","data":{"id":"call_1","name":"web_search","status":"completed"}}"#
        guard case let .toolProgress(progress)? = decode(data).first else {
            return XCTFail("evenement outil attendu")
        }
        XCTAssertEqual(progress.id, "call_1")
        XCTAssertEqual(progress.tool, "web_search")
        XCTAssertEqual(progress.status, "completed")
    }

    func testToolProgressWithPlainTextPayload() {
        guard case let .toolProgress(progress)? = decode("lecture du fichier", event: "hermes.tool.progress").first else {
            return XCTFail("evenement outil attendu")
        }
        XCTAssertEqual(progress.message, "lecture du fichier")
    }

    func testErrorObject() {
        XCTAssertEqual(decode(#"{"error":{"message":"modele inconnu"}}"#), [.serverError("modele inconnu")])
    }

    func testUnknownPayloadIsIgnored() {
        XCTAssertEqual(decode("pas du json"), [])
        XCTAssertEqual(decode(#"{"foo":"bar"}"#), [])
    }
}

final class HermesAPIClientTests: XCTestCase {
    func testNormalizedBaseURL() {
        XCTAssertEqual(HermesAPIClient.normalizedBaseURL("mon-mac.tailnet.ts.net")?.absoluteString, "https://mon-mac.tailnet.ts.net")
        XCTAssertEqual(HermesAPIClient.normalizedBaseURL(" https://mon-mac.tailnet.ts.net/v1/ ")?.absoluteString, "https://mon-mac.tailnet.ts.net")
        XCTAssertEqual(HermesAPIClient.normalizedBaseURL("http://192.168.1.10:8642")?.absoluteString, "http://192.168.1.10:8642")
        XCTAssertNil(HermesAPIClient.normalizedBaseURL(""))
        XCTAssertNil(HermesAPIClient.normalizedBaseURL("ftp://serveur"))
    }

    func testValidateMapsUnauthorized() {
        let response = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 401, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try HermesAPIClient.validate(response, body: Data())) { error in
            XCTAssertEqual(error as? HermesError, .unauthorized)
        }
    }

    func testValidateExtractsErrorMessage() {
        let response = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 500, httpVersion: nil, headerFields: nil)!
        let body = Data(#"{"error":{"message":"boom"}}"#.utf8)
        XCTAssertThrowsError(try HermesAPIClient.validate(response, body: body)) { error in
            XCTAssertEqual(error as? HermesError, .http(status: 500, message: "boom"))
        }
    }
}

final class ChatMessageToolTests: XCTestCase {
    func testToolUpdatesById() {
        var message = ChatMessage(role: .assistant, text: "")
        message.applyToolProgress(ToolProgress(id: "a", tool: "terminal", status: "running", message: "ls", raw: ""))
        message.applyToolProgress(ToolProgress(id: "a", tool: "terminal", status: "completed", message: nil, raw: ""))
        XCTAssertEqual(message.tools.count, 1)
        XCTAssertTrue(message.tools[0].isFinished)
        XCTAssertEqual(message.tools[0].detail, "ls")
    }

    func testNewToolFinishesPreviousOne() {
        var message = ChatMessage(role: .assistant, text: "")
        message.applyToolProgress(ToolProgress(id: nil, tool: "terminal", status: nil, message: "ls", raw: ""))
        message.applyToolProgress(ToolProgress(id: nil, tool: "web_search", status: nil, message: "meteo", raw: ""))
        XCTAssertEqual(message.tools.map(\.tool), ["terminal", "web_search"])
        XCTAssertTrue(message.tools[0].isFinished)
        XCTAssertFalse(message.tools[1].isFinished)
    }

    func testFailedStatus() {
        var message = ChatMessage(role: .assistant, text: "")
        message.applyToolProgress(ToolProgress(id: "x", tool: "terminal", status: "error", message: nil, raw: ""))
        XCTAssertTrue(message.tools[0].isFailed)
    }
}
