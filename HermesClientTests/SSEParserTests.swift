import XCTest
@testable import HermesClient

final class SSEParserTests: XCTestCase {
    /// Simule le parcours reel : octets -> lignes -> evenements.
    private func events(from stream: String) -> [SSEEvent] {
        var lines = LineBuffer()
        var parser = SSEParser()
        var result: [SSEEvent] = []
        for byte in stream.utf8 {
            if let line = lines.append(byte), let event = parser.parse(line: line) {
                result.append(event)
            }
        }
        if let rest = lines.flush(), let event = parser.parse(line: rest) {
            result.append(event)
        }
        if let event = parser.finish() {
            result.append(event)
        }
        return result
    }

    func testParsesOpenAIStyleChunks() {
        let stream = "data: {\"a\":1}\n\ndata: [DONE]\n\n"
        XCTAssertEqual(events(from: stream), [
            SSEEvent(event: nil, data: "{\"a\":1}", id: nil),
            SSEEvent(event: nil, data: "[DONE]", id: nil),
        ])
    }

    func testNamedEventAndId() {
        let stream = "event: hermes.tool.progress\nid: 7\ndata: {\"tool\":\"terminal\"}\n\n"
        XCTAssertEqual(events(from: stream), [
            SSEEvent(event: "hermes.tool.progress", data: "{\"tool\":\"terminal\"}", id: "7"),
        ])
    }

    func testEventNameIsResetBetweenEvents() {
        let stream = "event: custom\ndata: 1\n\ndata: 2\n\n"
        XCTAssertEqual(events(from: stream).map(\.event), ["custom", nil])
    }

    func testMultilineDataIsJoined() {
        let stream = "data: ligne 1\ndata: ligne 2\n\n"
        XCTAssertEqual(events(from: stream).first?.data, "ligne 1\nligne 2")
    }

    func testCRLFAndCommentsAreHandled() {
        let stream = ": keep-alive\r\n\r\ndata: ok\r\n\r\n"
        XCTAssertEqual(events(from: stream), [SSEEvent(event: nil, data: "ok", id: nil)])
    }

    func testValueWithoutSpaceAndColonsInValue() {
        let stream = "data:{\"url\":\"https://x\"}\n\n"
        XCTAssertEqual(events(from: stream).first?.data, "{\"url\":\"https://x\"}")
    }

    func testUnterminatedEventIsEmittedAtEnd() {
        XCTAssertEqual(events(from: "data: fin").first?.data, "fin")
    }

    func testUTF8IsPreserved() {
        XCTAssertEqual(events(from: "data: éèà 🚀\n\n").first?.data, "éèà 🚀")
    }
}
