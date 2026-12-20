import XCTest
@testable import HermesClient

/// Flux enregistre sur une vraie instance Hermes (nov. 2026), raccourci.
final class RecordedStreamTests: XCTestCase {
    private let stream = """
    data: {"id": "chatcmpl-1", "object": "chat.completion.chunk", "model": "hermes-agent", "choices": [{"index": 0, "delta": {"role": "assistant"}, "finish_reason": null}]}

    event: hermes.tool.progress
    data: {"tool": "search_files", "emoji": "\\ud83d\\udd0e", "label": "*", "toolCallId": "toolu_01", "status": "running"}

    event: hermes.tool.progress
    data: {"tool": "search_files", "emoji": "\\ud83d\\udd0e", "label": "*.md", "toolCallId": "toolu_02", "status": "running"}

    event: hermes.tool.progress
    data: {"tool": "search_files", "toolCallId": "toolu_01", "status": "completed"}

    data: {"id": "chatcmpl-1", "object": "chat.completion.chunk", "model": "hermes-agent", "choices": [{"index": 0, "delta": {"content": "Ton Bureau "}, "finish_reason": null}]}

    data: {"id": "chatcmpl-1", "object": "chat.completion.chunk", "model": "hermes-agent", "choices": [{"index": 0, "delta": {"content": "est vide."}, "finish_reason": null}]}

    data: {"id": "chatcmpl-1", "object": "chat.completion.chunk", "model": "hermes-agent", "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}}

    data: [DONE]


    """

    func testRecordedStreamBuildsMessage() {
        var lines = LineBuffer()
        var parser = SSEParser()
        var decoded: [HermesStreamEvent] = []
        for byte in stream.utf8 {
            if let line = lines.append(byte), let event = parser.parse(line: line) {
                decoded += HermesEventDecoder.decode(event)
            }
        }

        var message = ChatMessage(role: .assistant, text: "")
        for event in decoded {
            switch event {
            case let .textDelta(text): message.text += text
            case let .toolProgress(progress): message.applyToolProgress(progress)
            default: break
            }
        }

        XCTAssertEqual(message.text, "Ton Bureau est vide.")
        XCTAssertEqual(decoded.last, .done)
        // Deux appels paralleles du meme outil restent distincts grace a toolCallId.
        XCTAssertEqual(message.tools.map(\.key), ["toolu_01", "toolu_02"])
        XCTAssertEqual(message.tools[0].detail, "🔎 *")
        XCTAssertTrue(message.tools[0].isFinished)
    }
}
