import XCTest
@testable import HermesClient

final class Lot2MarkdownTests: XCTestCase {
    func testQuoteAndRule() {
        XCTAssertEqual(MarkdownBlock.parse("Avant\n> un\n> deux\n\n---\nFin"), [
            .paragraph("Avant"),
            .quote("un\ndeux"),
            .rule,
            .paragraph("Fin"),
        ])
    }

    func testRuleVariantsButNotListOrEmphasis() {
        XCTAssertEqual(MarkdownBlock.parse("***\n___\n- - -"), [.rule, .rule, .rule])
        XCTAssertEqual(MarkdownBlock.parse("**gras**"), [.paragraph("**gras**")])
        XCTAssertEqual(MarkdownBlock.parse("- a"), [.listItem(level: 0, marker: "•", text: "a")])
    }

    func testTableWithAlignmentsAndPadding() {
        let text = "| Outil | Durée | Statut |\n|:--|--:|:-:|\n| ls | 1,2 s | ok |\n| cat | 3 s |\n\nSuite"
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .table(header: ["Outil", "Durée", "Statut"], alignments: [.leading, .trailing, .center],
                   rows: [["ls", "1,2 s", "ok"], ["cat", "3 s", ""]]),
            .paragraph("Suite"),
        ])
    }

    func testTableWithoutOuterPipesAndEscapedPipe() {
        let text = "a | b\n--- | ---\nx \\| y | z"
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .table(header: ["a", "b"], alignments: [.leading, .leading], rows: [["x | y", "z"]]),
        ])
    }

    func testStreamingTableHeaderStaysParagraphUntilSeparator() {
        XCTAssertEqual(MarkdownBlock.parse("| a | b |"), [.paragraph("| a | b |")])
        XCTAssertEqual(MarkdownBlock.parse("| a | b |\n|---|---|"),
                       [.table(header: ["a", "b"], alignments: [.leading, .leading], rows: [])])
    }

    func testSeparatorWithMismatchedColumnsIsNotATable() {
        XCTAssertEqual(MarkdownBlock.parse("| a | b |\n|---|"), [.paragraph("| a | b |\n|---|")])
    }

    func testPipeInCodeBlockIsNotATable() {
        XCTAssertEqual(MarkdownBlock.parse("```\na | b\n--|--\n```"),
                       [.code(language: nil, code: "a | b\n--|--")])
    }

    func testTaskList() {
        XCTAssertEqual(MarkdownBlock.parse("- [ ] a faire\n- [x] fait\n* [X] aussi"), [
            .listItem(level: 0, marker: "☐", text: "a faire"),
            .listItem(level: 0, marker: "☑", text: "fait"),
            .listItem(level: 0, marker: "☑", text: "aussi"),
        ])
    }

    func testQuoteClosesBeforeCode() {
        XCTAssertEqual(MarkdownBlock.parse("> cite\n```\nx\n```"), [.quote("cite"), .code(language: nil, code: "x")])
    }
}

@MainActor
final class Lot2UnreadTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "lot2-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func conversation(profile: String?, at date: Date, lastRole: ChatRole = .assistant,
                              streaming: Bool = false, text: String = "ok") -> Conversation {
        var conversation = Conversation(title: "t", messages: [
            ChatMessage(role: .user, text: "q"),
            ChatMessage(role: lastRole, text: text, isStreaming: streaming),
        ].suffix(lastRole == .user ? 1 : 2).map { $0 })
        conversation.profile = profile
        conversation.updatedAt = date
        return conversation
    }

    func testNoUnreadBeforeSeed_thenCountsNewerAnswers() {
        let markers = ReadMarkers(defaults: defaults())
        let t0 = Date(timeIntervalSince1970: 1_000)
        let old = conversation(profile: "main", at: t0)
        XCTAssertEqual(markers.unreadCount(profile: "main", in: [old]), 0)
        markers.seed(profiles: ["main", nil], at: t0.addingTimeInterval(10))
        XCTAssertEqual(markers.unreadCount(profile: "main", in: [old]), 0)
        let fresh = conversation(profile: "main", at: t0.addingTimeInterval(60))
        let other = conversation(profile: "qa", at: t0.addingTimeInterval(60))
        XCTAssertEqual(markers.unreadCount(profile: "main", in: [old, fresh, other]), 1)
        markers.markSeen(profile: "main", at: t0.addingTimeInterval(120))
        XCTAssertEqual(markers.unreadCount(profile: "main", in: [old, fresh]), 0)
    }

    func testStreamingAndOwnMessagesAreNotUnread() {
        let markers = ReadMarkers(defaults: defaults())
        let t0 = Date(timeIntervalSince1970: 1_000)
        markers.seed(profiles: [nil], at: t0)
        let streaming = conversation(profile: nil, at: t0.addingTimeInterval(5), streaming: true)
        let mine = conversation(profile: nil, at: t0.addingTimeInterval(5), lastRole: .user)
        XCTAssertEqual(markers.unreadCount(profile: nil, in: [streaming, mine]), 0)
    }

    func testRoomsUnreadAndPersistence() {
        let store = defaults()
        let markers = ReadMarkers(defaults: store)
        var room = GroupRoom(roomID: "r1", name: "Salle", members: [], updatedAt: Date(), latestSeq: 10, host: "main")
        XCTAssertFalse(markers.hasUnread(room: room))
        markers.seed(rooms: [room])
        XCTAssertFalse(markers.hasUnread(room: room))
        room.latestSeq = 14
        XCTAssertTrue(markers.hasUnread(room: room))
        markers.markSeen(room: room, seq: 14)
        XCTAssertFalse(markers.hasUnread(room: room))
        markers.markSeen(room: room, seq: 3)  // ne recule jamais
        XCTAssertFalse(markers.hasUnread(room: room))
        // Persistance et isolation par hote.
        let reloaded = ReadMarkers(defaults: store)
        XCTAssertFalse(reloaded.hasUnread(room: room))
        var sameIDOtherHost = room
        sameIDOtherHost.host = "qa"
        sameIDOtherHost.latestSeq = 99
        XCTAssertFalse(reloaded.hasUnread(room: sameIDOtherHost), "repere absent : pas de non lu avant la premiere synchro")
    }
}

@MainActor
final class Lot2BotSummaryTests: XCTestCase {
    func testRowsOrderStateAndBotChatTarget() {
        let t0 = Date(timeIntervalSince1970: 5_000)
        var chat = Conversation(title: Bot.botChatTitle, messages: [ChatMessage(role: .assistant, text: "# Salut\nSuite")])
        chat.profile = "main"; chat.source = "desktop"; chat.updatedAt = t0
        var recent = Conversation(title: "x", messages: [ChatMessage(role: .user, text: "Fais ça"),
                                                         ChatMessage(role: .assistant, text: "", isStreaming: true)])
        recent.profile = "main"; recent.updatedAt = t0.addingTimeInterval(100)
        var qaConv = Conversation(title: "y", messages: [ChatMessage(role: .assistant, text: "ok")])
        qaConv.profile = "qa"; qaConv.updatedAt = t0.addingTimeInterval(500)
        var principal = Conversation(title: "z", messages: [ChatMessage(role: .assistant, text: "p")])
        principal.updatedAt = t0 - 1000

        let bots = [Bot(profile: "main", name: "Main"), Bot(profile: "qa", name: "QA"), Bot(profile: "veille", name: "Veille")]
        let rows = BotSummary.rows(bots: bots, conversations: [chat, recent, qaConv, principal],
                                   gateways: ["main": true, "qa": false]) { $0 == "qa" ? 2 : 0 }
        XCTAssertEqual(rows.map(\.id), ["default", "qa", "main", "veille"])
        let mac = rows[2]
        XCTAssertEqual(mac.conversationID, chat.id, "le Bot Chat prime sur la conversation la plus recente")
        XCTAssertEqual(mac.state, .running)
        XCTAssertEqual(mac.gatewayRunning, true)
        XCTAssertEqual(rows[1].unread, 2)
        XCTAssertEqual(rows[1].gatewayRunning, false)
        XCTAssertNil(rows[3].conversationID)
        XCTAssertNil(rows[3].state)
        XCTAssertEqual(rows[3].preview, "")
    }

    func testPreviewStripsMarkdownAndMarksOwnMessages() {
        let c1 = Conversation(title: "t", messages: [ChatMessage(role: .assistant, text: "## **Titre** `x`\nsuite")])
        XCTAssertEqual(BotSummary.preview(of: c1), "Titre x")
        let c2 = Conversation(title: "t", messages: [ChatMessage(role: .user, text: "Salut")])
        XCTAssertEqual(BotSummary.preview(of: c2), "Toi : Salut")
        XCTAssertEqual(BotSummary.preview(of: nil), "")
    }
}
