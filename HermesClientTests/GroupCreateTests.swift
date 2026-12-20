import XCTest
@testable import HermesClient

/// Faux serveur : une file de reponses, journal des requetes (corps lu depuis le flux).
final class GroupStub: URLProtocol {
    enum Reply { case http(Int, String), fail(URLError.Code) }
    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data)] = []
    nonisolated(unsafe) static var delay: TimeInterval = 0
    private static let lock = NSLock()

    static func reset() { lock.lock(); replies = []; requests = []; delay = 0; lock.unlock() }
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GroupStub.self]
        return URLSession(configuration: configuration)
    }
    static func posts(_ path: String) -> [(request: URLRequest, body: Data)] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.request.httpMethod == "POST" && $0.request.url?.path.hasSuffix(path) == true }
    }
    static func bodies(_ path: String) -> [[String: Any]] {
        posts(path).compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        } else { data = request.httpBody ?? Data() }
        Self.lock.lock()
        Self.requests.append((request, data))
        let reply = Self.replies.isEmpty ? Reply.http(500, "") : Self.replies.removeFirst()
        let delay = Self.delay
        Self.lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            switch reply {
            case let .fail(code): self.client?.urlProtocol(self, didFailWithError: URLError(code))
            case let .http(status, body):
                self.client?.urlProtocol(self, didReceive: HTTPURLResponse(url: self.request.url!, statusCode: status,
                                                                          httpVersion: nil, headerFields: nil)!,
                                         cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data(body.utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
    }
    override func stopLoading() {}
}

@MainActor
final class GroupCreateTests: XCTestCase {
    private let key = "api-key-123"
    private lazy var configuration = HermesConfiguration(baseURL: URL(string: "https://mac.example")!,
                                                         apiKey: key, model: "m")
    private let bots = [Bot(profile: "qa", name: "QA"), Bot(profile: "coder", name: "Coder"),
                        Bot(profile: "Confidentiel", name: "Confidentiel"), Bot(profile: "arch", name: "Arch")]
    private let created = #"{"room_id":"room-1","name":"Equipe","members":[{"profile":"arch","handle":"arch"},{"profile":"qa","handle":"qa"}],"created_at":1764600000.5,"idempotent":false,"extra":{"x":1}}"#

    override func setUp() { GroupStub.reset() }

    private var client: HermesAPIClient { HermesAPIClient(session: GroupStub.session()) }

    private func model(topic: String = "") -> NewGroupViewModel {
        let vm = NewGroupViewModel(bots: bots, client: client, directory: GroupDirectory(),
                                  privateProfiles: { ["Confidentiel"] }) { [configuration] in configuration }
        vm.name = "Equipe"
        vm.selected = ["qa", "arch"]
        vm.topic = topic
        return vm
    }

    // MARK: Client

    func testCreate201SendsSortedDedupedBodyWithoutRoomID() async throws {
        GroupStub.replies = [.http(201, created)]
        let result = try await client.createGroup(name: "  Equipe  ", members: ["coder", "qa", "qa", "Arch", "arch"],
                                                  clientRequestID: "abc-123", configuration: configuration)
        XCTAssertEqual(result.room.roomID, "room-1")
        XCTAssertFalse(result.idempotent)
        XCTAssertEqual(result.room.createdAt, Date(timeIntervalSince1970: 1764600000.5))
        let sent = try XCTUnwrap(GroupStub.posts("/api/groups").first)
        XCTAssertEqual(sent.request.url?.path, "/api/groups")
        let body = try XCTUnwrap(GroupStub.bodies("/api/groups").first)
        XCTAssertNil(body["room_id"])
        XCTAssertEqual(Set(body.keys), ["client_request_id", "name", "members"])
        XCTAssertEqual(body["name"] as? String, "Equipe")
        XCTAssertEqual(body["client_request_id"] as? String, "abc-123")
        let members = try XCTUnwrap(body["members"] as? [[String: String]])
        XCTAssertEqual(members.map { $0["profile"] }, ["Arch", "coder", "qa"])
        XCTAssertEqual(members.map { $0["handle"] }, ["Arch", "coder", "qa"])
    }

    func testUsesAPIKeyNotManagementToken() async throws {
        GroupStub.replies = [.http(201, created)]
        _ = try await client.createGroup(name: "G", members: ["qa", "arch"], clientRequestID: "id1",
                                         configuration: configuration)
        let sent = try XCTUnwrap(GroupStub.posts("/api/groups").first).request
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
        XCTAssertFalse((sent.value(forHTTPHeaderField: "Authorization") ?? "").contains("hmc_"))
        XCTAssertEqual(sent.url?.port, nil)
        XCTAssertNotEqual(sent.url?.port, 8443)
    }

    func testRetry200IdempotentDecodes() async throws {
        GroupStub.replies = [.http(200, created.replacingOccurrences(of: "false", with: "true"))]
        let result = try await client.createGroup(name: "G", members: ["qa", "arch"], clientRequestID: "id1",
                                                  configuration: configuration)
        XCTAssertTrue(result.idempotent)
    }

    func testTolerantDecodingOptionalFields() throws {
        let result = try GroupDecoder.created(from: Data(#"{"room_id":"r9","name":"N","members":[],"unknown":[1]}"#.utf8), host: nil)
        XCTAssertEqual(result.room.roomID, "r9")
        XCTAssertNil(result.room.createdAt)
        XCTAssertFalse(result.idempotent)
    }

    func testMissingOrEmptyRoomIDFails() async {
        for body in [#"{"name":"N"}"#, #"{"room_id":"","name":"N"}"#, #"{"room_id":"  "}"#, "pas du json"] {
            GroupStub.replies = [.http(201, body)]
            do {
                _ = try await client.createGroup(name: "G", members: ["qa", "arch"], clientRequestID: "id1",
                                                 configuration: configuration)
                XCTFail("doit echouer : \(body)")
            } catch { XCTAssertEqual(error as? GroupCreateError, .invalidResponse) }
        }
    }

    func testStatusMessagesAreFixedAndDoNotEchoInput() async {
        let cases: [(Int, GroupCreateError, String)] = [
            (400, .badRequest, "Création impossible : vérifiez le nom et les participants."),
            (403, .forbidden, "Ce groupe ne peut pas inclure ces participants."),
            (409, .conflict, "Cette création est déjà en cours avec d'autres paramètres. Réessayez."),
            (429, .rateLimited, "Trop de groupes ou trop de demandes. Réessayez plus tard."),
        ]
        for (status, expected, message) in cases {
            GroupStub.replies = [.http(status, #"{"error":"SECRET-CORPS Equipe qa"}"#)]
            do {
                _ = try await client.createGroup(name: "Equipe", members: ["qa", "arch"], clientRequestID: "id1",
                                                 configuration: configuration)
                XCTFail()
            } catch {
                XCTAssertEqual(error as? GroupCreateError, expected)
                XCTAssertEqual(error.localizedDescription, message)
                XCTAssertFalse(error.localizedDescription.contains("SECRET"))
            }
        }
    }

    func testTimeoutMapsToConnectionMessage() async {
        GroupStub.replies = [.fail(.timedOut)]
        do {
            _ = try await client.createGroup(name: "G", members: ["qa", "arch"], clientRequestID: "id1",
                                             configuration: configuration)
            XCTFail()
        } catch { XCTAssertEqual(error.localizedDescription, "Connexion impossible. Réessayez.") }
    }

    func testInvalidInputIsRefusedWithoutRequest() async {
        let attempts: [(String, [String], String)] = [
            ("   ", ["qa", "arch"], "id1"), ("G", ["qa"], "id1"), ("G", ["a", "b", "c", "d", "e", "f", "g"], "id1"),
            ("G\u{202E}x", ["qa", "arch"], "id1"), ("G\nx", ["qa", "arch"], "id1"),
            (String(repeating: "a", count: 201), ["qa", "arch"], "id1"), ("G", ["qa", "arch"], "id 1"),
            ("G", ["qa", "QA"], "id1"),
        ]
        for (name, members, id) in attempts {
            do {
                _ = try await client.createGroup(name: name, members: members, clientRequestID: id, configuration: configuration)
                XCTFail("devait refuser")
            } catch { XCTAssertEqual(error as? GroupCreateError, .badRequest) }
        }
        XCTAssertTrue(GroupStub.requests.isEmpty)
    }

    func testInputCleaningStripsControlAndFormatAndBounds() {
        XCTAssertEqual(GroupInputRules.clean("a\u{0007}b\u{200B}c\u{202E}d\ne"), "abcde")
        XCTAssertEqual(GroupInputRules.clean(String(repeating: "z", count: 500)).count, 200)
    }

    // MARK: Feuille

    func testExcludedProfileIsFilteredFromChoices() {
        XCTAssertEqual(model().bots.map(\.profile), ["qa", "coder", "arch"])
        XCTAssertTrue(GroupInputRules.isExcluded(" CONFIDENTIEL ", among: ["Confidentiel"]))
    }

    func testEmptyPrivateListExcludesOnlyDefault() {
        XCTAssertTrue(GroupInputRules.isExcluded("default", among: []))
        XCTAssertFalse(GroupInputRules.isExcluded("confidentiel", among: []))
        XCTAssertEqual(GroupInputRules.selectable(bots, among: []).map(\.profile), ["qa", "coder", "Confidentiel", "arch"])
        XCTAssertTrue(GroupInputRules.isExcluded(" CONFIDENTIEL ", among: ["Confidentiel"]))
        XCTAssertEqual(GroupInputRules.parsePrivateProfiles(" a, ,B ,"), ["a", "B"])
    }

    func testCreateButtonRange() {
        let vm = model()
        vm.selected = []
        XCTAssertFalse(vm.canCreate)
        vm.selected = ["qa"]
        XCTAssertFalse(vm.canCreate)
        vm.selected = ["qa", "arch"]
        XCTAssertTrue(vm.canCreate)
        let many = (1...7).map { Bot(profile: "b\($0)", name: "B\($0)") }
        let big = NewGroupViewModel(bots: many, client: client, directory: GroupDirectory(),
                                  privateProfiles: { ["Confidentiel"] }) { [configuration] in configuration }
        big.name = "G"
        big.selected = Set(many.prefix(6).map(\.profile))
        XCTAssertTrue(big.canCreate)
        big.selected = Set(many.map(\.profile))
        XCTAssertFalse(big.canCreate)
        let vm2 = model()
        vm2.name = "   "
        XCTAssertFalse(vm2.canCreate)
    }

    func testSuccessAddsRoomAndSendsTopicAfterCreation() async throws {
        GroupStub.replies = [.http(201, created), .http(200, "{}")]
        let directory = GroupDirectory()
        let vm = NewGroupViewModel(bots: bots, client: client, directory: directory) { [configuration] in configuration }
        vm.name = "Equipe"; vm.selected = ["qa", "arch"]; vm.topic = "  Parlez de tests  "
        await vm.create()
        XCTAssertEqual(vm.created?.room.roomID, "room-1")
        XCTAssertEqual(directory.rooms.map(\.roomID), ["room-1"])
        XCTAssertEqual(GroupStub.requests.map { $0.request.url?.path }, ["/api/groups", "/api/groups/room-1/messages"])
        let message = try XCTUnwrap(GroupStub.bodies("/messages").first)
        XCTAssertEqual(message["text"] as? String, "Parlez de tests")
        XCTAssertFalse(vm.created!.retry.isPending)
    }

    func testRetry200DoesNotDuplicateRoomInList() async {
        GroupStub.replies = [.fail(.timedOut), .http(200, created.replacingOccurrences(of: "false", with: "true"))]
        let directory = GroupDirectory()
        let vm = NewGroupViewModel(bots: bots, client: client, directory: directory) { [configuration] in configuration }
        vm.name = "Equipe"; vm.selected = ["qa", "arch"]
        await vm.create()
        XCTAssertEqual(vm.errorMessage, "Connexion impossible. Réessayez.")
        XCTAssertTrue(directory.rooms.isEmpty)
        await vm.create()
        XCTAssertEqual(vm.created?.room.roomID, "room-1")
        directory.add(vm.created!.room) // une relecture de la liste ne doit pas dupliquer
        XCTAssertEqual(directory.rooms.count, 1)
        let ids = GroupStub.bodies("/api/groups").map { $0["client_request_id"] as? String }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids[0], ids[1])
    }

    func testHomonymousRoomsStayDistinct() {
        let directory = GroupDirectory()
        let a = GroupRoom(roomID: "r1", name: "Equipe", members: [GroupMember(memberID: "qa", profile: "qa", displayName: nil)],
                          updatedAt: Date(), latestSeq: 0, host: nil, createdAt: Date(timeIntervalSince1970: 1764600000))
        var b = a
        b.roomID = "r2"
        b.createdAt = Date(timeIntervalSince1970: 1764700000)
        directory.add(a); directory.add(b)
        XCTAssertEqual(directory.rooms.count, 2)
        XCTAssertNotEqual(a.detailSummary, b.detailSummary)
        XCTAssertTrue(a.detailSummary.hasPrefix("qa · "))
    }

    func testFailuresKeepSheetOpenWithFixedMessage() async {
        for (status, text) in [(400, "Création impossible : vérifiez le nom et les participants."),
                               (403, "Ce groupe ne peut pas inclure ces participants."),
                               (409, "Cette création est déjà en cours avec d'autres paramètres. Réessayez."),
                               (429, "Trop de groupes ou trop de demandes. Réessayez plus tard.")] {
            GroupStub.reset()
            GroupStub.replies = [.http(status, "{}")]
            let vm = model()
            await vm.create()
            XCTAssertEqual(vm.errorMessage, text)
            XCTAssertNil(vm.created)
            XCTAssertFalse(vm.isCreating)
        }
    }

    func testTopicFailureOpensRoomAndNeverRecreates() async throws {
        GroupStub.replies = [.http(201, created), .http(500, "{}"), .http(200, "{}")]
        let vm = model(topic: "Sujet")
        await vm.create()
        let opened = try XCTUnwrap(vm.created)
        XCTAssertEqual(opened.room.roomID, "room-1")
        XCTAssertTrue(opened.retry.isPending)
        XCTAssertEqual(TopicRetry.failureMessage, "La salle est créée, mais le sujet n'a pas été envoyé.")
        XCTAssertEqual(GroupStub.bodies("/api/groups").count, 1)
        await opened.retry.resend()
        XCTAssertFalse(opened.retry.isPending)
        XCTAssertEqual(GroupStub.bodies("/api/groups").count, 1, "Renvoyer ne doit jamais recreer")
        let messages = GroupStub.bodies("/messages")
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["client_event_id"] as? String, messages[1]["client_event_id"] as? String)
    }

    func testDoubleTapSendsSingleRequest() async {
        GroupStub.delay = 0.3
        GroupStub.replies = [.http(201, created)]
        let vm = model()
        async let first: Void = vm.create()
        async let second: Void = vm.create()
        _ = await (first, second)
        XCTAssertEqual(GroupStub.bodies("/api/groups").count, 1)
    }

    func testRequestIDRegeneratedOnlyWhenNameOrMembersChange() async {
        GroupStub.replies = [.http(429, "{}"), .http(429, "{}"), .http(429, "{}"), .http(429, "{}")]
        let vm = model()
        await vm.create()
        await vm.create() // retry identique
        vm.name = "Equipe 2"
        await vm.create() // nom change
        vm.selected = ["qa", "arch", "coder"]
        await vm.create() // participants changes
        let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
        XCTAssertEqual(ids.count, 4)
        XCTAssertEqual(ids[0], ids[1])
        XCTAssertNotEqual(ids[1], ids[2])
        XCTAssertNotEqual(ids[2], ids[3])
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertTrue(ids.allSatisfy(GroupInputRules.isValid(clientRequestID:)))
    }

    func testGatewayErrorsMapToNetworkAndReuseSameKey() async {
        for status in [502, 503, 504] {
            GroupStub.reset()
            GroupStub.replies = [.http(status, #"{"error":"not_ready"}"#), .http(status, "{}"), .http(201, created)]
            let directory = GroupDirectory()
            let vm = NewGroupViewModel(bots: bots, client: client, directory: directory) { [configuration] in configuration }
            vm.name = "Equipe"; vm.selected = ["qa", "arch"]
            await vm.create()
            XCTAssertEqual(vm.errorMessage, "Connexion impossible. Réessayez.", "\(status)")
            XCTAssertNil(vm.created)
            XCTAssertTrue(directory.rooms.isEmpty, "salle non ajoutee sur \(status)")
            XCTAssertEqual(GroupStub.bodies("/api/groups").count, 1, "une requete par appui")
            await vm.create()
            XCTAssertEqual(GroupStub.bodies("/api/groups").count, 2)
            XCTAssertTrue(directory.rooms.isEmpty)
            await vm.create()
            XCTAssertEqual(GroupStub.bodies("/api/groups").count, 3)
            let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
            XCTAssertEqual(Set(ids).count, 1, "meme client_request_id apres \(status)")
            XCTAssertEqual(vm.created?.room.roomID, "room-1")
            XCTAssertEqual(directory.rooms.count, 1)
        }
    }

    func testClientMapsGatewayStatusesToNetwork() async {
        for status in [502, 503, 504] {
            GroupStub.replies = [.http(status, "{}")]
            do {
                _ = try await client.createGroup(name: "Equipe", members: ["qa", "arch"], clientRequestID: "id1", configuration: configuration)
                XCTFail()
            } catch { XCTAssertEqual(error as? GroupCreateError, .network) }
        }
    }

    func testCreateHintExplainsDisabledButton() {
        let vm = NewGroupViewModel(bots: bots, client: client, directory: GroupDirectory(),
                                  privateProfiles: { ["Confidentiel"] }) { [configuration] in configuration }
        XCTAssertEqual(vm.createHint, "Choisissez un nom et de 2 à 6 Bots.")
        vm.name = "Equipe"; vm.selected = ["qa", "arch"]
        XCTAssertEqual(vm.createHint, "")
    }

    func testTopicNoticeIsFixedAndNothingPersisted() {
        XCTAssertEqual(TopicRetry.notKeptNotice, "Si tu quittes l’app, le sujet ne sera pas conservé.")
    }

    func testNewKeyAfter409ButSameKeyAfterTimeout() async {
        GroupStub.replies = [.fail(.timedOut), .fail(.timedOut), .http(409, "{}"), .http(409, "{}"), .http(201, created)]
        let vm = model()
        await vm.create()   // timeout
        await vm.create()   // retry reseau identique : meme cle
        await vm.create()   // 409
        await vm.create()   // apres 409 : nouvelle cle, rejoue sans changement
        await vm.create()   // 409 de nouveau => encore une nouvelle cle
        let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
        XCTAssertEqual(ids.count, 5)
        XCTAssertEqual(ids[0], ids[1])
        XCTAssertEqual(ids[1], ids[2])
        XCTAssertNotEqual(ids[2], ids[3])
        XCTAssertNotEqual(ids[3], ids[4])
        XCTAssertEqual(vm.created?.room.roomID, "room-1")
    }

    func testLegacy400ForSameKeyDifferentBodyGivesFixed400Message() async {
        GroupStub.replies = [.http(400, #"{"error":"client_request_id reuse with different body"}"#)]
        let vm = model()
        await vm.create()
        XCTAssertEqual(vm.errorMessage, "Création impossible : vérifiez le nom et les participants.")
        XCTAssertNil(vm.created)
        XCTAssertFalse(vm.isCreating)
    }

    // MARK: Issue certaine / incertaine

    private func failureLeavesFlag(_ reply: GroupStub.Reply, expected: Bool, _ label: String,
                                   file: StaticString = #filePath, line: UInt = #line) async {
        GroupStub.reset()
        GroupStub.replies = [reply]
        let vm = model()
        await vm.create()
        XCTAssertEqual(vm.pendingUncertain, expected, label, file: file, line: line)
        XCTAssertEqual(vm.errorMessage != nil, true, label, file: file, line: line)
        XCTAssertNil(vm.created, file: file, line: line)
    }

    func testCertainFailuresNeedNoConfirmation() async {
        await failureLeavesFlag(.http(503, #"{"error":{"code":"not_ready","message":"x"}}"#), expected: false, "503 not_ready")
        await failureLeavesFlag(.fail(.cannotConnectToHost), expected: false, "connexion refusee")
        for status in [400, 401, 403, 409, 429] {
            await failureLeavesFlag(.http(status, "{}"), expected: false, "\(status)")
        }
    }

    func testUncertainFailuresRequireConfirmation() async {
        await failureLeavesFlag(.http(503, ""), expected: true, "503 vide")
        await failureLeavesFlag(.http(503, #"{"error":{"code":"overloaded"}}"#), expected: true, "503 autre code")
        await failureLeavesFlag(.http(503, "pas du json not_ready"), expected: true, "503 mal forme")
        await failureLeavesFlag(.http(503, #"{"error":"not_ready"}"#), expected: true, "503 error texte")
        await failureLeavesFlag(.http(504, "{}"), expected: true, "504")
        await failureLeavesFlag(.http(502, "{}"), expected: true, "502")
        await failureLeavesFlag(.http(500, "{}"), expected: true, "500")
        await failureLeavesFlag(.fail(.timedOut), expected: true, "timeout")
        await failureLeavesFlag(.fail(.networkConnectionLost), expected: true, "connexion perdue")
        await failureLeavesFlag(.fail(.notConnectedToInternet), expected: true, "autre erreur reseau")
        await failureLeavesFlag(.http(201, "pas du json"), expected: true, "reponse invalide")
    }

    func testNetworkMessageIsSameForCertainAndUncertain() async {
        for reply in [GroupStub.Reply.http(503, #"{"error":{"code":"not_ready"}}"#), .fail(.cannotConnectToHost),
                      .http(504, ""), .fail(.timedOut)] {
            GroupStub.reset()
            GroupStub.replies = [reply]
            let vm = model()
            await vm.create()
            XCTAssertEqual(vm.errorMessage, "Connexion impossible. Réessayez.")
        }
        XCTAssertEqual(NewGroupViewModel.closeConfirmationMessage,
                       "La création a peut-être abouti. Vérifiez la liste avant de recommencer.")
    }

    func testFlagIsMonotoneUntilSuccess() async {
        GroupStub.replies = [.http(504, ""), .http(503, #"{"error":{"code":"not_ready"}}"#), .http(409, "{}"),
                             .http(400, "{}"), .fail(.cannotConnectToHost), .http(201, created)]
        let vm = model()
        await vm.create()
        XCTAssertTrue(vm.pendingUncertain)
        for _ in 0..<4 { await vm.create(); XCTAssertTrue(vm.pendingUncertain, "echec certain ne leve pas l'indicateur") }
        await vm.create()
        XCTAssertFalse(vm.pendingUncertain, "apres succes")
        XCTAssertNotNil(vm.created)
    }

    func testRenameThenCertain400KeepsFlagWithNewKey() async {
        GroupStub.replies = [.http(504, ""), .http(400, "{}")]
        let vm = model()
        await vm.create()
        let first = vm.clientRequestID
        vm.name = "Autre nom"
        await vm.create()
        XCTAssertNotEqual(vm.clientRequestID, first)
        XCTAssertTrue(vm.pendingUncertain)
    }

    func testStayThenCertainRetryKeepsFlagAndSameKey() async {
        GroupStub.replies = [.http(504, ""), .http(400, "{}")]
        let vm = model()
        await vm.create()
        await vm.create()
        XCTAssertTrue(vm.pendingUncertain)
        let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids[0], ids[1])
    }

    func testCloseAnywayAbandonsAndReopenedSheetIsClean() async {
        GroupStub.replies = [.http(504, ""), .http(201, created)]
        let vm = model()
        await vm.create()
        let old = vm.clientRequestID
        XCTAssertTrue(vm.pendingUncertain)
        vm.abandonPending()
        XCTAssertFalse(vm.pendingUncertain)
        let reopened = model()
        XCTAssertFalse(reopened.pendingUncertain)
        XCTAssertNotEqual(reopened.clientRequestID, old)
    }

    func testSuccessOnNewKeyAfter504AddsRoom() async {
        GroupStub.replies = [.http(504, ""), .http(201, created)]
        let directory = GroupDirectory()
        let vm = NewGroupViewModel(bots: bots, client: client, directory: directory) { [configuration] in configuration }
        vm.name = "Equipe"; vm.selected = ["qa", "arch"]
        await vm.create()
        vm.name = "Equipe 2"
        await vm.create()
        let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
        XCTAssertNotEqual(ids[0], ids[1])
        XCTAssertEqual(directory.rooms.map(\.roomID), ["room-1"])
        XCTAssertFalse(vm.pendingUncertain)
    }

    func testProxyAndMalformedBodiesAreUncertain() async {
        for body in ["<html><body>503 Service Unavailable</body></html>", "", "{}", #"{"code":"not_ready"}"#,
                     #"{"detail":{"error":{"code":"not_ready"}}}"#, #"{"error":{"code":"other","note":"not_ready"}}"#,
                     #"{"error":{"code":"not_ready"}"#] {
            await failureLeavesFlag(.http(503, body), expected: true, "503 \(body)")
        }
        await failureLeavesFlag(.http(200, #"{"name":"N"}"#), expected: true, "200 sans room_id")
        await failureLeavesFlag(.http(201, #"{"room_id":""}"#), expected: true, "201 room_id vide")
    }

    func testStayingKeepsSameKeyAfterUncertainFailure() async {
        GroupStub.replies = [.http(504, ""), .http(201, created)]
        let vm = model()
        await vm.create()
        XCTAssertTrue(vm.pendingUncertain) // la feuille demande confirmation ; « Rester » ne change rien
        let before = vm.clientRequestID
        await vm.create()
        XCTAssertEqual(vm.clientRequestID, before)
        let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
        XCTAssertEqual(ids, [before, before])
    }

    func testOnlyOneRoomAfter504ThenIdempotent200() async {
        GroupStub.replies = [.http(504, ""), .http(200, created.replacingOccurrences(of: "false", with: "true"))]
        let directory = GroupDirectory()
        let vm = NewGroupViewModel(bots: bots, client: client, directory: directory) { [configuration] in configuration }
        vm.name = "Equipe"; vm.selected = ["qa", "arch"]
        await vm.create()
        XCTAssertTrue(vm.pendingUncertain)
        XCTAssertTrue(directory.rooms.isEmpty)
        await vm.create()
        XCTAssertFalse(vm.pendingUncertain)
        XCTAssertEqual(directory.rooms.count, 1)
        XCTAssertEqual(directory.rooms.first?.roomID, "room-1")
        XCTAssertEqual(vm.created?.room.roomID, "room-1")
        let ids = GroupStub.bodies("/api/groups").compactMap { $0["client_request_id"] as? String }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids[0], ids[1])
    }
}
