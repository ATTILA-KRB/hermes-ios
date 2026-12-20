import XCTest
@testable import HermesClient

final class SessionsPaginationTests: XCTestCase {
    private let configuration = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "k", model: "m")

    private func page(_ range: Range<Int>, hasMore: Bool) -> String {
        let items = range.map { #"{"id":"s\#($0)","source":"local","started_at":1,"last_active":\#($0),"message_count":1}"# }
        return #"{"data":[\#(items.joined(separator: ","))],"has_more":\#(hasMore)}"#
    }

    func testFollowsHasMoreWithOffsetAndDedupes() async throws {
        var offsets: [String] = []
        MgmtStub.handler = { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let offset = query.first { $0.name == "offset" }?.value ?? ""
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "200")
            offsets.append(offset)
            switch offset {
            case "0": return (200, self.page(0..<200, hasMore: true))
            case "200": return (200, self.page(199..<400, hasMore: true))   // s199 en double
            default: return (200, self.page(400..<450, hasMore: false))
            }
        }
        let sessions = try await HermesAPIClient(session: MgmtStub.session()).listSessions(configuration: configuration)
        XCTAssertEqual(offsets, ["0", "200", "400"])
        XCTAssertEqual(sessions.count, 450)
    }

    func testStopsAtMaxSessionsAndSmallLimitIsASinglePage() async throws {
        var calls = 0
        MgmtStub.handler = { _ in calls += 1; return (200, self.page(0..<200, hasMore: true)) }
        let client = HermesAPIClient(session: MgmtStub.session())
        _ = try await client.listSessions(maxSessions: 400, configuration: configuration)
        XCTAssertEqual(calls, 2)
        calls = 0
        _ = try await client.listSessions(limit: 1, configuration: configuration)
        XCTAssertEqual(calls, 1)
    }
}
