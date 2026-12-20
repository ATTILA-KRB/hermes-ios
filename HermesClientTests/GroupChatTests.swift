import XCTest
@testable import HermesClient

final class GroupChatTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    private let members = [GroupMember(memberID: "coder", profile: "coder", displayName: nil),
                           GroupMember(memberID: "qa", profile: "qa", displayName: "QA")]

    func testRoomsKeepHostAndSkipDisbanded() throws {
        let rooms = try GroupDecoder.rooms(from: data("""
        {"rooms":[{"room_id":"room-coder","name":"coder","members":[{"member_id":"coder","profile":"coder",
        "handle":"coder","target":{"kind":"local","profile":"coder"}},{"member_id":"qa","profile":"qa"}],
        "authority_gateway_id":"install:x","authority_epoch":1,"revision":3,"created_at":1764600000.5,
        "updated_at":1764610000.5,"latest_seq":28},
        {"room_id":"room-old","name":"Old","members":[],"authority_gateway_id":"x","authority_epoch":1,
        "revision":1,"created_at":1,"updated_at":2,"disbanded_at":3.0}],"next_offset":null}
        """), host: "main")
        XCTAssertEqual(rooms.count, 1)
        XCTAssertEqual(rooms[0].roomID, "room-coder")
        XCTAssertEqual(rooms[0].host, "main")
        XCTAssertEqual(rooms[0].id, "main/room-coder")
        XCTAssertEqual(rooms[0].memberSummary, "coder, qa")
        XCTAssertEqual(rooms[0].latestSeq, 28)
    }

    func testThreadShowsMessagesAndHidesTechnicalEvents() throws {
        let page = try GroupDecoder.log(from: data("""
        {"events":[
         {"room_id":"r","seq":1,"event_id":"c","kind":"room.context_set","actor":{"id":"room-control","kind":"system"},
          "payload":{"purpose":"p","routing":"lead"},"created_at":1.0},
         {"room_id":"r","seq":2,"event_id":"user:a","kind":"message.user","actor":{"id":"desktop","kind":"user"},
          "payload":{"attachments":[],"text":"on en est ou ?","thread_id":"t1"},"created_at":2.0},
         {"room_id":"r","seq":3,"event_id":"as","kind":"room.assignment","actor":{"id":"install:x","kind":"gateway"},
          "payload":{"discussion_event_id":"user:a","member_ids":["coder"]},"created_at":3.0},
         {"room_id":"r","seq":5,"event_id":"m1","kind":"message.member","actor":{"id":"coder","kind":"member","profile":"coder"},
          "payload":{"discussion_event_id":"user:a","text":"**Point d'etape**","round_index":0},"created_at":5.0},
         {"room_id":"r","seq":6,"event_id":"m2","kind":"message.member","actor":{"id":"qa","kind":"member","profile":"qa"},
          "payload":{"text":"tests OK"},"created_at":6.0},
         {"room_id":"r","seq":7,"event_id":"s","kind":"turn.settled","actor":{"id":"install:x","kind":"gateway"},
          "payload":{"passed":true},"created_at":7.0}
        ],"cursor":7,"latest_seq":7,"has_more":false,"authority":{"gateway_id":"install:x","epoch":1}}
        """))
        XCTAssertEqual(page.latestSeq, 7)
        XCTAssertFalse(page.hasMore)
        let thread = GroupDecoder.thread(page.events, members: members)
        XCTAssertEqual(thread.map(\.seq), [2, 5, 6])
        XCTAssertEqual(thread[0].kind, .user)
        XCTAssertEqual(thread[0].text, "on en est ou ?")
        XCTAssertEqual(thread[1].kind, .member(name: "coder"))
        // Nom affiche du membre (roster) quand l'evenement n'en porte pas.
        XCTAssertEqual(thread[2].kind, .member(name: "QA"))
    }

    func testBoundedDiscussionCanContinueOnlyOnce() throws {
        func event(_ seq: Int, _ kind: String, _ payload: [String: String]) -> RawGroupEvent {
            RawGroupEvent(seq: seq, kind: kind, actorKind: "gateway", actorID: "x", actorProfile: nil,
                          actorName: nil, payload: payload, createdAt: Date(timeIntervalSince1970: Double(seq)))
        }
        let user = event(1, "message.user", ["text": "go"])
        let bounded = event(4, "room.activity", ["status": "bounded", "reason_code": "max_rounds",
                                                 "discussion_event_id": "user:a"])
        let settled = event(5, "room.activity", ["status": "settled", "discussion_event_id": "user:a"])
        var thread = GroupDecoder.thread([user, bounded, settled], members: [])
        XCTAssertEqual(thread.count, 2)
        XCTAssertEqual(thread[1].kind, .paused(discussionEventID: "user:a", canContinue: true))
        XCTAssertEqual(thread[1].text, "Discussion en pause : nombre de tours atteint.")

        let continued = event(6, "room.continued", ["discussion_event_id": "user:a"])
        thread = GroupDecoder.thread([user, bounded, settled, continued], members: [])
        XCTAssertEqual(thread[1].kind, .paused(discussionEventID: "user:a", canContinue: false))

        // Un nouveau message ouvre une autre discussion : l'ancienne pause n'est plus relancable.
        thread = GroupDecoder.thread([user, bounded, event(9, "message.user", ["text": "autre"])], members: [])
        XCTAssertEqual(thread[1].kind, .paused(discussionEventID: "user:a", canContinue: false))
    }

    func testActivityNamesRunningMembers() throws {
        let activity = try GroupDecoder.activity(from: data("""
        {"room":{"room_id":"r"},"driver_status":{"running":true,"working":true,"blocked":false,"counts":{},
         "pending_actions":[],"peer_routes":[],"member_activity":[
          {"member_id":"coder","status":"running","tool":"terminal"},{"member_id":"qa","status":"queued"}]},
         "context":{"purpose":"Moteur LLM","notes":"","routing":"lead","lead_member_id":"coder"}}
        """), members: members)
        XCTAssertTrue(activity.working)
        XCTAssertEqual(activity.purpose, "Moteur LLM")
        XCTAssertEqual(activity.label, "coder répond… (terminal)")

        let idle = try GroupDecoder.activity(from: data(#"{"room":{},"driver_status":{"working":false,"member_activity":[]}}"#),
                                             members: members)
        XCTAssertNil(idle.label)
    }
}
