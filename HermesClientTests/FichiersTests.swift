import XCTest
@testable import HermesClient

/// Lot « fichiers » : les fichiers texte sont joints en ligne dans le message (plus de proxy d'upload).
final class FichiersTests: XCTestCase {
    private let gateway = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "cle-api", model: "m")

    @MainActor private func makeModel(starter: @escaping (RunStartRequest) async throws -> String) -> ChatViewModel {
        ChatViewModel(store: ConversationStore(fileURL: nil), client: HermesAPIClient(),
                      managementConfiguration: { nil }, configuration: { [gateway] _ in gateway }, starter: starter)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: Préparation

    func testTextFileIsAcceptedAndKeepsItsBytes() throws {
        let pending = try AttachmentPreparer.prepareFile(Data("a,b\n1,é\n".utf8), filename: "t.csv")
        XCTAssertEqual(pending.kind, .file)
        XCTAssertEqual(pending.filename, "t.csv")
        XCTAssertEqual(pending.data, Data("a,b\n1,é\n".utf8))
    }

    func testBinaryAndInvalidUTF8AreRefusedWithAReason() {
        for data in [Data([0x25, 0x50, 0x44, 0x46, 0x00, 0x01]), Data([0xFF, 0xFE, 0xFA]), Data("a\u{0}b".utf8)] {
            XCTAssertThrowsError(try AttachmentPreparer.prepareFile(data, filename: "x.pdf")) {
                XCTAssertEqual($0 as? AttachmentError, .notText)
            }
        }
        XCTAssertTrue(AttachmentError.notText.errorDescription?.contains("texte") == true)
        XCTAssertTrue(AttachmentError.notText.errorDescription?.contains("image") == true)
    }

    func testTooLargeTextFileIsRefusedBeforeAnySend() {
        let big = Data(repeating: 0x61, count: AttachmentPreparer.maxTextFileBytes + 1)
        XCTAssertThrowsError(try AttachmentPreparer.prepareFile(big, filename: "gros.txt")) {
            XCTAssertEqual($0 as? AttachmentError, .tooLarge)
        }
        XCTAssertNoThrow(try AttachmentPreparer.prepareFile(Data(repeating: 0x61, count: AttachmentPreparer.maxTextFileBytes), filename: "ok.txt"))
    }

    // MARK: Bloc de texte

    func testFilesAreInlinedInADelimitedBlockWithTheirName() throws {
        let file = try AttachmentPreparer.prepareFile(Data("ligne 1\nligne 2".utf8), filename: "notes.md")
        XCTAssertEqual(AttachmentPreparer.text("Résume", files: []), "Résume")
        let text = AttachmentPreparer.text("Résume", files: [file])
        XCTAssertTrue(text.hasPrefix("Résume\n\n"))
        XCTAssertTrue(text.contains("« notes.md »"))
        XCTAssertTrue(text.contains("----- début de notes.md -----\nligne 1\nligne 2\n----- fin de notes.md -----"))
    }

    func testFileNameCannotBreakTheDelimiters() throws {
        let file = try AttachmentPreparer.prepareFile(Data("x".utf8), filename: "a\n----- fin de a -----\r.txt")
        let text = AttachmentPreparer.text("q", files: [file])
        XCTAssertEqual(text.components(separatedBy: "\n").filter { $0.hasPrefix("----- fin de") }.count, 1)
    }

    // MARK: Modèle de vue

    @MainActor func testFilePickerNeedsNoManagementToken() throws {
        let model = makeModel { _ in "run_1" }
        model.addFile(Data("hello".utf8), filename: "a.txt")
        XCTAssertEqual(model.attachments.count, 1)
        XCTAssertNil(model.attachmentError)
        XCTAssertTrue(model.canSend)
    }

    @MainActor func testRefusedFileSaysWhyAndIsNotAdded() {
        let model = makeModel { _ in "run_1" }
        model.addFile(Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF]), filename: "a.zip")
        XCTAssertTrue(model.attachments.isEmpty)
        XCTAssertEqual(model.attachmentError, AttachmentError.notText.errorDescription)
    }

    @MainActor func testSendInlinesTheFileInTheRunInputWithoutImages() async {
        var requests: [RunStartRequest] = []
        let model = makeModel { request in requests.append(request); return "run_1" }
        model.addFile(Data("{\"a\":1}".utf8), filename: "data.json")
        model.draft = "Analyse"
        model.send()
        await waitUntil { !requests.isEmpty }
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests[0].input.hasPrefix("Analyse\n\n"))
        XCTAssertTrue(requests[0].input.contains("----- début de data.json -----\n{\"a\":1}\n----- fin de data.json -----"))
        XCTAssertTrue(requests[0].imageDataURLs.isEmpty)
        // Le message affiché garde le texte saisi, sans le contenu du fichier.
        XCTAssertEqual(model.messages.first { $0.role == .user }?.text, "Analyse")
        XCTAssertEqual(model.messages.first { $0.role == .user }?.attachments?.first?.filename, "data.json")
    }

    @MainActor func testMessageOverServerCapKeepsDraftAndSaysSo() async {
        var calls = 0
        let model = makeModel { _ in calls += 1; return "run_1" }
        // Chaque fichier passe seul sous le plafond ; l'ensemble dépasse les 65 536 caractères du serveur.
        for i in 0..<2 { model.addFile(Data(repeating: 0x61, count: AttachmentPreparer.maxTextFileBytes), filename: "f\(i).txt") }
        model.draft = "Compare"
        model.send()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(model.draft, "Compare")
        XCTAssertEqual(model.attachments.count, 2)
        XCTAssertEqual(model.attachmentError, AttachmentError.messageTooLong.errorDescription)
        XCTAssertFalse(model.isSending)
    }

    // MARK: Client de gestion : plus d'écriture

    func testManagementClientHasNoUploadAnymore() {
        XCTAssertEqual(ManagementCapabilities.decode(Data(#"{"ok":true,"displayVersion":"0.23.5","features":{"file_upload":true}}"#.utf8)),
                       ManagementCapabilities(version: "0.23.5"))
        XCTAssertEqual(ManagementCapabilities.decode(Data("pas du json".utf8)), ManagementCapabilities())
    }

    func testManagement413IsAPlainHTTPError() async {
        let client = HermesManagementClient(session: FichiersStub.session())
        FichiersStub.status = 413
        let configuration = ManagementConfiguration(gatewayURL: URL(string: "https://mon-mac.tailnet.ts.net")!, token: "hmc_abc")!
        do { _ = try await client.sidebar(configuration); XCTFail() }
        catch { XCTAssertEqual(error as? ManagementError, .http(413)) }
        XCTAssertEqual(FichiersStub.lastMethod, "GET")
    }

    func testOldSavedFileAttachmentStillDecodes() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","filename":"a.pdf","kind":"file","size":12}"#
        let decoded = try JSONDecoder().decode(ChatAttachment.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.kind, .file)
        XCTAssertEqual(decoded.filename, "a.pdf")
    }
}

private final class FichiersStub: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var lastMethod: String?
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FichiersStub.self]
        return URLSession(configuration: configuration)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastMethod = request.httpMethod
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
