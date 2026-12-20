import XCTest
@testable import HermesClient

final class IrohParserTests: XCTestCase {
    /// Rejoue `bytes` par morceaux de `size` octets et rassemble tout ce que l'analyseur rend.
    private func run(_ text: String, size: Int? = nil, head: Bool = false) throws
        -> (head: HTTPResponseParser.Head?, body: String, ended: Bool)
    {
        let bytes = Data(text.utf8)
        var parser = HTTPResponseParser(isHeadRequest: head)
        var events: [HTTPResponseParser.Event] = []
        let step = size ?? max(bytes.count, 1)
        var index = 0
        while index < bytes.count {
            let end = min(index + step, bytes.count)
            events += try parser.feed(bytes[index..<end])
            index = end
        }
        events += try parser.finish()
        var head: HTTPResponseParser.Head?
        var body = Data()
        var ended = false
        for event in events {
            switch event {
            case let .head(value): head = value
            case let .body(data): body.append(data)
            case .end: ended = true
            }
        }
        return (head, String(decoding: body, as: UTF8.self), ended)
    }

    func testContentLength() throws {
        let r = try run("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 15\r\n\r\n{\"status\":\"ok\"}")
        XCTAssertEqual(r.head?.status, 200)
        XCTAssertEqual(r.head?.reason, "OK")
        XCTAssertEqual(r.body, "{\"status\":\"ok\"}")
        XCTAssertTrue(r.ended)
    }

    func testHeadersAreCaseInsensitiveAndMultiple() throws {
        let r = try run("HTTP/1.1 200 OK\r\ncontent-LENGTH: 0\r\nSet-Cookie: a=1\r\nset-cookie: b=2\r\nX-Vide:\r\n\r\n")
        XCTAssertEqual(r.head?.value(for: "Content-Length"), "0")
        XCTAssertEqual(r.head?.values(for: "SET-COOKIE"), ["a=1", "b=2"])
        XCTAssertEqual(r.head?.value(for: "x-vide"), "")
        XCTAssertTrue(r.ended)
    }

    func testChunkedWithExtensionsAndTrailers() throws {
        let text = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;ext=1\r\nhello\r\nA\r\n, monde!!!\r\n0\r\nX-Fin: 1\r\n\r\n"
        let r = try run(text)
        XCTAssertEqual(r.body, "hello, monde!!!")
        XCTAssertTrue(r.ended)
    }

    func testChunkedHexSizeIsCaseInsensitive() throws {
        let r = try run("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nb\r\nabcdefghijk\r\n0\r\n\r\n")
        XCTAssertEqual(r.body, "abcdefghijk")
    }

    func testSSEChunkedOneByteAtATime() throws {
        let events = "data: {\"a\":1}\n\ndata: [DONE]\n\n"
        var text = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n"
        for part in ["data: {\"a\":1}\n\n", "data: [DONE]\n\n"] {
            text += String(part.utf8.count, radix: 16) + "\r\n" + part + "\r\n"
        }
        text += "0\r\n\r\n"
        let r = try run(text, size: 1)
        XCTAssertEqual(r.body, events)
        XCTAssertTrue(r.ended)
    }

    func testEveryChunkingGivesTheSameResult() throws {
        let text = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"
        for size in 1...text.utf8.count {
            let r = try run(text, size: size)
            XCTAssertEqual(r.body, "abcde", "decoupage \(size)")
            XCTAssertTrue(r.ended, "decoupage \(size)")
        }
    }

    func testBodyUntilEndOfStreamWithoutLength() throws {
        let r = try run("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\nrien d'annonce", size: 4)
        XCTAssertEqual(r.body, "rien d'annonce")
        XCTAssertTrue(r.ended)
    }

    func testInformationalResponsesAreSkipped() throws {
        let r = try run("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok", size: 3)
        XCTAssertEqual(r.head?.status, 200)
        XCTAssertEqual(r.body, "ok")
    }

    func testNoBodyFor204And304AndHead() throws {
        let r204 = try run("HTTP/1.1 204 No Content\r\nContent-Length: 5\r\n\r\n")
        XCTAssertEqual(r204.body, "")
        XCTAssertTrue(r204.ended)
        let r304 = try run("HTTP/1.1 304 Not Modified\r\n\r\n")
        XCTAssertTrue(r304.ended)
        let rHead = try run("HTTP/1.1 200 OK\r\nContent-Length: 1234\r\n\r\n", head: true)
        XCTAssertEqual(rHead.body, "")
        XCTAssertTrue(rHead.ended)
    }

    func testErrorStatusKeepsItsBody() throws {
        let r = try run("HTTP/1.1 401 Unauthorized\r\nContent-Length: 10\r\n\r\n{\"e\":\"no\"}")
        XCTAssertEqual(r.head?.status, 401)
        XCTAssertEqual(r.body, "{\"e\":\"no\"}")
    }

    // MARK: - Erreurs

    func testTruncatedBodyIsAnError() {
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .truncated)
        }
    }

    func testCutInTheMiddleOfAChunkIsAnError() {
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhel")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .truncated)
        }
        // Coupure avant le chunk final `0` : aussi tronque.
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .truncated)
        }
    }

    func testTruncatedHeadIsAnError() {
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nContent-Le")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .truncated)
        }
        XCTAssertThrowsError(try run("")) { XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .truncated) }
    }

    func testMalformedInputsAreExplicitErrors() {
        XCTAssertThrowsError(try run("pas du http\r\n\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .malformedStatusLine)
        }
        XCTAssertThrowsError(try run("HTTP/1.1 20 OK\r\n\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .malformedStatusLine)
        }
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nsans deux points\r\n\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .malformedHeader)
        }
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nContent-Length: abc\r\n\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .invalidContentLength)
        }
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .invalidContentLength)
        }
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .malformedChunk)
        }
        XCTAssertThrowsError(try run("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nabXX0\r\n\r\n")) {
            XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .malformedChunk)
        }
    }

    func testOversizedHeadIsRefused() {
        let huge = "HTTP/1.1 200 OK\r\nX: " + String(repeating: "a", count: HTTPResponseParser.maxHeaderBytes + 10)
        XCTAssertThrowsError(try run(huge)) { XCTAssertEqual($0 as? HTTPResponseParser.ParseError, .headerTooLarge) }
    }
}
