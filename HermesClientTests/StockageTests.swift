import XCTest
@testable import HermesClient

/// Faux serveur du lot stockage : une fonction repond selon la requete.
final class StockageStub: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StockageStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let reply = Self.handler?(request) ?? (500, "")
        Self.lock.unlock()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.0,
                                                              httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class StockageTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("stockage-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("conversations.json")
        suiteName = "hermes-stockage-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        StockageStub.handler = nil
        StockageStub.requests = []
    }

    override func tearDown() {
        // Droits remis avant le nettoyage (test de fichier illisible).
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeStore() -> ConversationStore { ConversationStore(fileURL: fileURL, defaults: defaults) }

    private func backups(prefix: String = "conversations.corrupt-") -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    private func encoded(_ conversations: [Conversation]) throws -> Data { try JSONEncoder().encode(conversations) }

    // MARK: - 1. Chargement tolerant

    func testFileMissingIsNotACorruption() {
        let store = makeStore()
        XCTAssertTrue(store.conversations.isEmpty)
        XCTAssertTrue(backups().isEmpty)
        store.upsert(Conversation(title: "A"))
        store.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testUndecodableFileIsBackedUpBeforeAnyWrite() throws {
        let garbage = Data("pas du json{".utf8)
        try garbage.write(to: fileURL)

        let store = makeStore()
        XCTAssertTrue(store.conversations.isEmpty)
        let copies = backups()
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: copies[0]), garbage)

        store.upsert(Conversation(title: "Nouvelle"))
        store.flush()
        XCTAssertEqual(makeStore().conversations.map(\.title), ["Nouvelle"])
        XCTAssertEqual(try Data(contentsOf: copies[0]), garbage, "la copie reste intacte")
    }

    func testOneUnreadableConversationDoesNotLoseTheOthers() throws {
        let good = Conversation(title: "Bonne", messages: [ChatMessage(role: .user, text: "salut")])
        let list = try JSONSerialization.jsonObject(with: encoded([good])) as! [Any]
        let mixed = try JSONSerialization.data(withJSONObject: list + [["id": "pas-un-uuid", "title": 3]])
        try mixed.write(to: fileURL)

        let store = makeStore()
        XCTAssertEqual(store.conversations.map(\.title), ["Bonne"])
        XCTAssertEqual(backups().count, 1)
        XCTAssertEqual(try Data(contentsOf: backups()[0]), mixed)
    }

    func testHealthyFileMakesNoBackup() throws {
        try encoded([Conversation(title: "A"), Conversation(title: "B")]).write(to: fileURL)
        XCTAssertEqual(makeStore().conversations.count, 2)
        XCTAssertTrue(backups().isEmpty)
    }

    func testUnreadableExistingFileBlocksWritesUntilReadSucceeds() throws {
        let onDisk = Conversation(title: "Sur disque")
        let original = try encoded([onDisk])
        try original.write(to: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)

        let store = makeStore()
        XCTAssertTrue(store.conversations.isEmpty)
        store.upsert(Conversation(title: "En memoire"))
        store.flush()
        XCTAssertNotNil(store.lastSaveError, "la sauvegarde suspendue est signalee")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        XCTAssertEqual(try Data(contentsOf: fileURL), original, "rien n'a ete ecrit tant que la lecture echouait")
        XCTAssertTrue(backups().isEmpty)

        // La lecture reussit de nouveau : le contenu du disque est repris, puis l'ecriture permise.
        store.upsert(Conversation(title: "Autre"))
        store.flush()
        XCTAssertNil(store.lastSaveError)
        XCTAssertEqual(Set(makeStore().conversations.map(\.title)), ["Sur disque", "En memoire", "Autre"])
    }

    func testCorruptProjectsFileIsBackedUpAndKeepsReadableOnes() throws {
        let projectsURL = directory.appendingPathComponent("conversations.projects.json")
        let good = try JSONSerialization.jsonObject(with: JSONEncoder().encode([Project(name: "Alpha")])) as! [Any]
        let mixed = try JSONSerialization.data(withJSONObject: good + [["name": 42]])
        try mixed.write(to: projectsURL)

        let store = makeStore()
        XCTAssertEqual(store.projects.map(\.name), ["Alpha"])
        let copies = backups(prefix: "conversations.projects.corrupt-")
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try Data(contentsOf: copies[0]), mixed)
    }

    // MARK: - 2. updatedAt

    func testUpsertWithoutChangeKeepsUpdatedAtAndOrder() throws {
        let store = ConversationStore(fileURL: nil)
        var older = Conversation(title: "Ancienne")
        older.updatedAt = Date(timeIntervalSince1970: 1_000)
        var newer = Conversation(title: "Recente")
        newer.updatedAt = Date(timeIntervalSince1970: 2_000)
        store.upsert(older)
        store.upsert(newer)
        let stamped = store.conversations.first { $0.title == "Ancienne" }!
        let order = store.conversations.map(\.id)

        // Meme contenu (comme `persist()` sans modification) : rien ne bouge.
        store.upsert(stamped)
        XCTAssertEqual(store.conversations.first { $0.id == stamped.id }?.updatedAt, stamped.updatedAt)
        XCTAssertEqual(store.conversations.map(\.id), order)

        var edited = stamped
        edited.messages.append(ChatMessage(role: .user, text: "suite"))
        store.upsert(edited)
        XCTAssertEqual(store.conversations.first?.id, stamped.id)
        XCTAssertGreaterThan(store.conversations[0].updatedAt, stamped.updatedAt)
    }

    // MARK: - 7. Ecriture

    func testCoalescedWritesKeepTheLastValue() throws {
        let store = makeStore()
        var conversation = Conversation(title: "T")
        for index in 0..<50 {
            conversation.messages.append(ChatMessage(role: .user, text: "m\(index)"))
            store.upsert(conversation)
        }
        store.flush()
        XCTAssertEqual(makeStore().conversations[0].messages.count, 50)
    }

    func testWriteFailureIsExposed() {
        let store = ConversationStore(fileURL: directory.appendingPathComponent("absent/conversations.json"),
                                      defaults: defaults)
        store.upsert(Conversation(title: "A"))
        store.flush()
        XCTAssertNotNil(store.lastSaveError)
    }

    func testWrittenFileHasFirstUnlockProtection() throws {
        let store = makeStore()
        store.upsert(Conversation(title: "A"))
        store.flush()
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let protection = attributes[.protectionKey] as? FileProtectionType
        // Le simulateur ne rapporte pas toujours la protection ; si elle l'est, c'est la bonne.
        if let protection { XCTAssertEqual(protection, .completeUntilFirstUserAuthentication) }
    }

    // MARK: - 5. Widget

    func testWidgetDedupeIgnoresGeneratedAt() {
        let item = WidgetSnapshot.Item(id: UUID(), number: 1, title: "T", state: .running,
                                       updatedAt: Date(timeIntervalSince1970: 5))
        let first = WidgetSnapshot.make(running: 1, items: [item], now: Date(timeIntervalSince1970: 100))
        let later = WidgetSnapshot.make(running: 1, items: [item], now: Date(timeIntervalSince1970: 200))
        XCTAssertNotEqual(first, later)
        XCTAssertFalse(WidgetBridge.shouldPublish(later, after: first))
        XCTAssertTrue(WidgetBridge.shouldPublish(later, after: nil))
        let changed = WidgetSnapshot.make(running: 0, items: [item], now: Date(timeIntervalSince1970: 300))
        XCTAssertTrue(WidgetBridge.shouldPublish(changed, after: first))
    }

    // MARK: - 6. Duree

    func testDurationSurvivesNonFiniteAndNegative() {
        let french = Locale(identifier: "fr_FR")
        XCTAssertEqual(TaskFormat.duration(.nan, locale: french), "—")
        XCTAssertEqual(TaskFormat.duration(.infinity, locale: french), "—")
        XCTAssertEqual(TaskFormat.duration(-.infinity, locale: french), "—")
        XCTAssertEqual(TaskFormat.duration(-5, locale: french), "0,0 s")
        XCTAssertFalse(TaskFormat.duration(1e300, locale: french).isEmpty)
        XCTAssertEqual(TaskFormat.duration(125.4, locale: french), "2 min 05 s")
    }

    // MARK: - 4. Salles

    func testDirectoryKeepsRoomsOfFailingHost() {
        func room(_ id: String, host: String?, at time: TimeInterval) -> GroupRoom {
            GroupRoom(roomID: id, name: id, members: [], updatedAt: Date(timeIntervalSince1970: time), latestSeq: 0, host: host)
        }
        let previous = [room("a", host: nil, at: 10), room("b", host: "qa", at: 30), room("c", host: "qa", at: 20)]
        let merged = GroupDirectory.merged(previous: previous, results: [
            (host: nil, rooms: [room("a2", host: nil, at: 40)]),
            (host: "qa", rooms: nil),
        ])
        XCTAssertEqual(merged.map(\.roomID), ["a2", "b", "c"])
        // Hote joignable mais sans salle : elles disparaissent vraiment.
        XCTAssertEqual(GroupDirectory.merged(previous: previous, results: [(host: "qa", rooms: [])]).count, 0)
    }

    // MARK: - 3. Evenements de groupe

    func testGroupPagesAreMergedAsTheyArriveEvenIfALaterPageFails() async throws {
        func event(_ seq: Int) -> String {
            #"{"room_id":"r","seq":\#(seq),"event_id":"e\#(seq)","kind":"message.user","actor":{"id":"d","kind":"user"},"payload":{"text":"m\#(seq)"},"created_at":\#(seq).0}"#
        }
        var served = 0
        StockageStub.handler = { request in
            guard request.url?.path.hasSuffix("/log") == true else { return (200, #"{"status":"idle"}"#) }
            let since = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "since_seq" }?.value
            served += 1
            switch (since, served) {
            case ("0", _): return (200, #"{"events":[\#(event(1)),\#(event(2))],"cursor":2,"latest_seq":3,"has_more":true}"#)
            case ("2", 2): return (500, "")
            default: return (200, #"{"events":[\#(event(3))],"cursor":3,"latest_seq":3,"has_more":false}"#)
            }
        }
        let room = GroupRoom(roomID: "r", name: "R", members: [], updatedAt: Date(), latestSeq: 3, host: nil)
        let configuration = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!,
                                                apiKey: "cle-de-test", model: "m")
        let model = GroupChatViewModel(room: room, client: HermesAPIClient(session: StockageStub.session()),
                                       configurationProvider: { _ in configuration })

        await model.refresh()
        XCTAssertEqual(model.events.map(\.seq), [1, 2], "la premiere page est conservee malgre l'echec de la suivante")
        XCTAssertEqual(model.latestSeq, 2)
        XCTAssertNotNil(model.errorMessage)

        await model.refresh()
        XCTAssertEqual(model.events.map(\.seq), [1, 2, 3])
        XCTAssertEqual(model.latestSeq, 3)
    }

    // MARK: - 8. Export

    func testExportIsProtectedAndCleanedUp() throws {
        let url = try ConversationExport.write(title: "Test", messages: [ChatMessage(role: .user, text: "salut")],
                                               directory: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        // Un export suivant supprime le precedent.
        let second = try ConversationExport.write(title: "Test", messages: [], directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))

        ConversationExport.remove(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.deletingLastPathComponent().path))

        _ = try ConversationExport.write(title: "Reste", messages: [], directory: directory)
        let other = directory.appendingPathComponent("autre-dossier")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertEqual(ConversationExport.cleanUp(in: directory), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "seuls les hermes-export-* sont supprimes")
    }

    // MARK: - 9. Import de fichier

    func testReadFileChecksSizeBeforeReading() async throws {
        let url = directory.appendingPathComponent("gros.bin")
        try Data(count: 200).write(to: url)
        do {
            _ = try await AttachmentPreparer.readFile(at: url, maxBytes: 100)
            XCTFail("aurait du refuser")
        } catch {
            XCTAssertEqual(error as? AttachmentError, .tooLarge)
        }
        let data = try await AttachmentPreparer.readFile(at: url, maxBytes: 300)
        XCTAssertEqual(data.count, 200)
    }
}
