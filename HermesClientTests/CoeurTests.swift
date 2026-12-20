import XCTest
import UIKit
@testable import HermesClient

/// Serveur factice du lot « cœur » : un gestionnaire par test, requetes enregistrees.
final class CoeurStub: URLProtocol {
    struct Reply {
        var status = 200
        var body = "{}"
        var contentType = "application/json"
        /// Reponse jamais terminee (flux d'evenements ouvert).
        var hang = false
    }

    nonisolated(unsafe) static var handler: (URLRequest, Data?) -> Reply = { _, _ in Reply() }
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: Data?)] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping (URLRequest, Data?) -> Reply = { _, _ in Reply() }) {
        lock.lock(); defer { lock.unlock() }
        self.handler = handler
        requests = []
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoeurStub.self]
        return URLSession(configuration: configuration)
    }

    static func client() -> HermesAPIClient { HermesAPIClient(session: session()) }

    /// Requetes dont le chemin se termine par `suffix`.
    static func calls(_ suffix: String) -> [(request: URLRequest, body: Data?)] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.request.url?.path.hasSuffix(suffix) == true }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read)
        Self.lock.lock()
        Self.requests.append((request, body))
        let handler = Self.handler
        Self.lock.unlock()
        let reply = handler(request, body)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                       headerFields: ["Content-Type": reply.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if reply.hang { return }
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// Generateur pseudo-aleatoire a graine fixe (bruit reproductible).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        // splitmix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Reglages, reseau des executions, plafond d'image.
@MainActor
final class CoeurTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private let config = HermesConfiguration(baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!,
                                             apiKey: "cle-test", model: "m")

    override func setUp() {
        super.setUp()
        suiteName = "hermes-coeur-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        CoeurStub.reset()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - 1. Adresse enregistree refusee a l'envoi

    func testConfigurationRefusesStoredAddressTheValidatorRefuses() {
        let refused: [(String, ServerAddressValidator.Refusal)] = [
            ("https://mon-mac", .shortName),                       // frappe partielle
            ("http://mon-mac.tailnet.ts.net", .scheme),
            ("https://mon-mac.tailnet.ts.net:8443", .port),
            ("https://mon-mac.tailnet.ts.net/v1", .path),
            ("https://100.64.0.1", .ipv4),
        ]
        for (stored, reason) in refused {
            defaults.set(stored, forKey: AppSettings.baseURLKey)
            XCTAssertThrowsError(try AppSettings.configuration(defaults: defaults, allowLocal: false), stored) {
                XCTAssertEqual($0 as? HermesError, .addressRefused(reason), stored)
            }
        }
        // Local : seulement si le build l'autorise.
        defaults.set("https://localhost", forKey: AppSettings.baseURLKey)
        XCTAssertThrowsError(try AppSettings.configuration(defaults: defaults, allowLocal: false)) {
            XCTAssertEqual($0 as? HermesError, .addressRefused(.local))
        }
        XCTAssertNoThrow(try AppSettings.configuration(defaults: defaults, allowLocal: true))
        // Rien d'enregistre : message d'adresse manquante.
        defaults.removeObject(forKey: AppSettings.baseURLKey)
        XCTAssertThrowsError(try AppSettings.configuration(defaults: defaults)) {
            XCTAssertEqual($0 as? HermesError, .invalidBaseURL)
        }
    }

    func testConfigurationAcceptsValidStoredAddress() throws {
        defaults.set("https://mon-mac.tailnet.ts.net", forKey: AppSettings.baseURLKey)
        let configuration = try AppSettings.configuration(profile: "main", defaults: defaults)
        XCTAssertEqual(configuration.baseURL.absoluteString, "https://mon-mac.tailnet.ts.net")
        XCTAssertEqual(configuration.profile, "main")
    }

    func testBotTestAndSaveSendsNothingToARefusedAddress() async {
        defaults.set("https://mon-mac", forKey: AppSettings.baseURLKey)
        let bot = Bot(profile: "main", name: "Mac")
        do {
            try await AppSettings.testAndSaveBot(bot, apiKey: "k", defaults: defaults, client: CoeurStub.client())
            XCTFail("adresse refusee attendue")
        } catch {
            XCTAssertEqual(error as? HermesError, .addressRefused(.shortName))
        }
        XCTAssertTrue(CoeurStub.requests.isEmpty)
        XCTAssertTrue(AppSettings.bots(defaults: defaults).isEmpty)
    }

    func testManagementConfigurationIgnoresRefusedAddress() throws {
        let previous = KeychainStore.read(account: AppSettings.mgmtTokenAccount)
        defer { if let previous { try? KeychainStore.save(previous, account: AppSettings.mgmtTokenAccount) } else { AppSettings.clearMgmtToken() } }
        try KeychainStore.save("hmc_0123abcd_" + String(repeating: "A", count: 43), account: AppSettings.mgmtTokenAccount)
        defaults.set("https://mon-mac.tailnet.ts.net:8443", forKey: AppSettings.baseURLKey)
        XCTAssertNil(AppSettings.managementConfiguration(defaults: defaults))
        defaults.set("https://mon-mac.tailnet.ts.net", forKey: AppSettings.baseURLKey)
        XCTAssertNotNil(AppSettings.managementConfiguration(defaults: defaults))
    }

    func testFailedTestDoesNotWriteAddressNorKey() async {
        CoeurStub.reset { _, _ in .init(status: 401, body: #"{"error":{"message":"bad key"}}"#) }
        let keyBefore = AppSettings.apiKey
        do {
            _ = try await AppSettings.testAndSave(baseURL: "https://mon-mac.tailnet.ts.net", apiKey: "autre-cle",
                                                  model: "m", defaults: defaults, client: CoeurStub.client())
            XCTFail("401 attendu")
        } catch {
            XCTAssertEqual(error as? HermesError, .unauthorized)
        }
        XCTAssertNil(defaults.string(forKey: AppSettings.baseURLKey))
        XCTAssertEqual(AppSettings.apiKey, keyBefore)
    }

    func testConnectionNeedsTestOnlyWhenAddressOrKeyChanged() {
        defaults.set("https://mon-mac.tailnet.ts.net", forKey: AppSettings.baseURLKey)
        func needs(_ url: String, _ key: String) -> Bool {
            AppSettings.connectionNeedsTest(baseURL: url, apiKey: key, defaults: defaults, storedKey: "cle")
        }
        XCTAssertFalse(needs("https://mon-mac.tailnet.ts.net", "cle"))
        XCTAssertFalse(needs(" HTTPS://MON-MAC.tailnet.ts.net. ", "cle"))   // meme adresse une fois normalisee
        XCTAssertFalse(needs("https://mon-mac.tailnet.ts.net", ""))          // cle videe : suppression, sans test
        XCTAssertTrue(needs("https://autre.tailnet.ts.net", "cle"))
        XCTAssertTrue(needs("https://mon-mac.tailnet.ts.net", "nouvelle"))
        XCTAssertTrue(needs("https://mon-mac", "cle"))                       // frappe partielle : test (refuse)
    }

    // MARK: - 7. Reseau des executions

    func testRunEventsSendsLastEventIDWhenResuming() async throws {
        CoeurStub.reset { _, _ in
            .init(body: "id: 8\ndata: {\"event\":\"run.completed\",\"output\":\"ok\",\"seq\":8}\n\n",
                  contentType: "text/event-stream")
        }
        var events: [RunEvent] = []
        for try await (seq, event, _) in CoeurStub.client().runEvents(runID: "run_1", after: 7, configuration: config) {
            XCTAssertEqual(seq, 8)
            events.append(event)
        }
        XCTAssertEqual(events, [.finished(RunOutcome(status: "completed", output: "ok", error: nil))])
        let call = try XCTUnwrap(CoeurStub.calls("/v1/runs/run_1/events").first)
        XCTAssertEqual(call.request.httpMethod, "GET")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Last-Event-ID"), "7")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-test")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
    }

    func testRunEventsWithoutAfterSendsNoLastEventID() async throws {
        CoeurStub.reset { _, _ in .init(body: "", contentType: "text/event-stream") }
        for try await _ in CoeurStub.client().runEvents(runID: "run_2", after: nil, configuration: config) {}
        let call = try XCTUnwrap(CoeurStub.calls("/v1/runs/run_2/events").first)
        XCTAssertNil(call.request.value(forHTTPHeaderField: "Last-Event-ID"))
    }

    func testRunEvents404ThrowsStreamGone() async {
        CoeurStub.reset { _, _ in .init(status: 404, body: #"{"error":{"message":"run not found"}}"#) }
        do {
            for try await _ in CoeurStub.client().runEvents(runID: "run_old", after: nil, configuration: config) {}
            XCTFail("RunStreamGone attendu")
        } catch {
            XCTAssertTrue(error is RunStreamGone, "\(error)")
        }
    }

    func testRunStatus404ReturnsNil() async throws {
        CoeurStub.reset { _, _ in .init(status: 404, body: #"{"error":{"message":"run not found"}}"#) }
        let outcome = try await CoeurStub.client().runStatus(runID: "run_old", configuration: config)
        XCTAssertNil(outcome)
        let call = try XCTUnwrap(CoeurStub.calls("/v1/runs/run_old").first)
        XCTAssertEqual(call.request.httpMethod, "GET")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-test")
    }

    func testRunStatusDecodesTerminalOutcome() async throws {
        CoeurStub.reset { _, _ in .init(body: #"{"status":"completed","output":"fait"}"#) }
        let outcome = try await CoeurStub.client().runStatus(runID: "run_3", configuration: config)
        XCTAssertEqual(outcome, RunOutcome(status: "completed", output: "fait", error: nil))
    }

    func testStopRunPostsToStopRoute() async throws {
        try await CoeurStub.client().stopRun(runID: "run_4", configuration: config)
        let call = try XCTUnwrap(CoeurStub.calls("/v1/runs/run_4/stop").first)
        XCTAssertEqual(call.request.httpMethod, "POST")
        XCTAssertEqual(call.request.url?.path, "/v1/runs/run_4/stop")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer cle-test")
    }

    func testStopRunFailureIsReported() async {
        CoeurStub.reset { _, _ in .init(status: 500, body: #"{"error":{"message":"boom"}}"#) }
        do {
            try await CoeurStub.client().stopRun(runID: "run_5", configuration: config)
            XCTFail("erreur attendue")
        } catch {
            XCTAssertNotNil(error as? HermesError)
        }
    }

    // MARK: - 7. SessionSync : intervalle minimal

    func testSessionSyncRespectsMinimumInterval() async {
        CoeurStub.reset { _, _ in .init(body: #"{"data":[]}"#) }
        SessionSync.resetLastSuccess()
        defer { SessionSync.resetLastSuccess() }
        let store = ConversationStore(fileURL: nil)
        let client = CoeurStub.client()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = start
        let configurations = { [config] in [config] }

        await SessionSync.refresh(store: store, minimumInterval: 60, client: client, now: { clock }, configurations: configurations)
        XCTAssertEqual(CoeurStub.calls("/api/sessions").count, 1)

        clock = start.addingTimeInterval(30)   // trop tot : aucune requete
        await SessionSync.refresh(store: store, minimumInterval: 60, client: client, now: { clock }, configurations: configurations)
        XCTAssertEqual(CoeurStub.calls("/api/sessions").count, 1)

        clock = start.addingTimeInterval(61)   // intervalle ecoule
        await SessionSync.refresh(store: store, minimumInterval: 60, client: client, now: { clock }, configurations: configurations)
        XCTAssertEqual(CoeurStub.calls("/api/sessions").count, 2)

        // Sans intervalle (ouverture d'ecran forcee) : toujours une requete.
        await SessionSync.refresh(store: store, minimumInterval: 0, client: client, now: { clock }, configurations: configurations)
        XCTAssertEqual(CoeurStub.calls("/api/sessions").count, 3)
    }

    // MARK: - 7. Plafond image 4 Mo

    func testNoisyImageStaysUnder4MB() throws {
        // Bruit a graine fixe : un JPEG de bruit pleine taille depasse 4 Mo au premier essai.
        var generator = SeededGenerator(seed: 42)
        let side = 3000
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let value = generator.next()
            pixels[index] = UInt8(truncatingIfNeeded: value)
            pixels[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
            pixels[index + 2] = UInt8(truncatingIfNeeded: value >> 16)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let png = try XCTUnwrap(UIImage(cgImage: cgImage).pngData())
        let pending = try AttachmentPreparer.prepareImage(png, filename: "bruit.png")
        XCTAssertLessThanOrEqual(pending.data.count, AttachmentPreparer.maxImageBytes)
        XCTAssertGreaterThan(pending.data.count, 100_000, "le bruit doit rester du bruit")
        XCTAssertEqual(pending.filename, "bruit.jpg")
        let image = try XCTUnwrap(UIImage(data: pending.data))
        XCTAssertLessThanOrEqual(max(image.size.width * image.scale, image.size.height * image.scale),
                                 AttachmentPreparer.maxImageSide)
    }
}
