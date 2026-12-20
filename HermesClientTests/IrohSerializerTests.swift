import XCTest
@testable import HermesClient

final class IrohSerializerTests: XCTestCase {
    private let id = String(repeating: "ab", count: 32)

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    func testGetKeepsPathAndEncodedQueryAsIs() throws {
        let url = URL(string: "hermes-iroh://\(id)/api/sessions?title=Bot%20Chat&limit=1&q=a%2Fb")!
        let head = try HTTPRequestSerializer.head(method: "GET", url: url,
                                                  headers: [("Authorization", "Bearer cle")], bodyLength: nil)
        XCTAssertEqual(text(head), "GET /api/sessions?title=Bot%20Chat&limit=1&q=a%2Fb HTTP/1.1\r\n"
            + "Host: 127.0.0.1\r\nConnection: close\r\nAuthorization: Bearer cle\r\n\r\n")
    }

    func testEmptyPathBecomesSlash() throws {
        let head = try HTTPRequestSerializer.head(method: "GET", url: URL(string: "hermes-iroh://\(id)")!,
                                                  headers: [], bodyLength: nil)
        XCTAssertTrue(text(head).hasPrefix("GET / HTTP/1.1\r\n"))
    }

    func testPostWithBodyHasContentLength() throws {
        let url = URL(string: "hermes-iroh://\(id)/v1/chat/completions")!
        let head = try HTTPRequestSerializer.head(method: "post", url: url,
                                                  headers: [("Content-Type", "application/json")], bodyLength: 27)
        XCTAssertEqual(text(head), "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
            + "Content-Type: application/json\r\nContent-Length: 27\r\n\r\n")
    }

    func testImposedHeadersOverrideTheCallersOnes() throws {
        let url = URL(string: "hermes-iroh://\(id)/x")!
        let head = try HTTPRequestSerializer.head(
            method: "POST", url: url,
            headers: [("host", "evil.example"), ("Connection", "keep-alive"), ("Content-Length", "999"),
                      ("Transfer-Encoding", "chunked")],
            bodyLength: 3)
        XCTAssertEqual(text(head), "POST /x HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Length: 3\r\n\r\n")
    }

    func testPostWithoutBodyAnnouncesZeroLength() throws {
        let head = try HTTPRequestSerializer.head(method: "POST", url: URL(string: "hermes-iroh://\(id)/x")!,
                                                  headers: [], bodyLength: nil)
        XCTAssertTrue(text(head).contains("Content-Length: 0\r\n"))
    }

    func testCRLFInHeadersIsRefused() {
        let url = URL(string: "hermes-iroh://\(id)/x")!
        for (name, value) in [("X-A", "ok\r\nX-Injecte: 1"), ("X-A", "a\nb"), ("X-A", "a\rb"),
                              ("X-A\r\nX-B", "v"), ("X A", "v"), ("X:A", "v")] {
            XCTAssertThrowsError(try HTTPRequestSerializer.head(method: "GET", url: url, headers: [(name, value)],
                                                                bodyLength: nil), "\(name)=\(value)")
        }
        XCTAssertThrowsError(try HTTPRequestSerializer.head(method: "GET\r\nX: 1", url: url, headers: [], bodyLength: nil))
    }
}
