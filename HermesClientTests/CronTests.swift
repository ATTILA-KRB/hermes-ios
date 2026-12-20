import XCTest
@testable import HermesClient

/// Serveur factice dédié aux tâches planifiées : garde méthode, chemin, requête et corps.
final class CronStub: URLProtocol {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data?] = []
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var responseBody = "{}"

    static func reset(status: Int = 200, body: String = "{}") {
        requests = []; bodies = []
        self.status = status; responseBody = body
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CronStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        var data: Data?
        if let body = request.httpBody { data = body } else if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                collected.append(buffer, count: count)
            }
            data = collected
        }
        Self.bodies.append(data)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Tâches planifiées : décodage de la forme réelle, endpoints et view model.
@MainActor
final class CronTests: XCTestCase {
    private let configuration = HermesConfiguration(
        baseURL: URL(string: "https://mon-mac.tailnet.ts.net")!, apiKey: "sk-test", model: "m")

    private var client: HermesAPIClient { HermesAPIClient(session: CronStub.session()) }

    override func setUp() { super.setUp(); CronStub.reset() }

    /// Forme observée sur le serveur (noms et prompts remplacés).
    private static let jobJSON = """
    {"id":"164615960e4a","name":"tache-a","prompt":"","skills":[],"skill":null,"model":null,
     "script":"mon-script.sh","no_agent":true,
     "schedule":{"kind":"interval","minutes":120,"display":"every 120m"},"schedule_display":"every 120m",
     "repeat":{"times":null,"completed":647},"enabled":true,"state":"scheduled","paused_at":null,
     "paused_reason":null,"created_at":"2026-09-04T00:55:55.935588+02:00",
     "next_run_at":"2026-12-12T00:21:09.734961+01:00","last_run_at":"2026-12-11T22:21:09.734961+01:00",
     "last_status":"ok","last_error":null,"failure_streak":0,"deliver":"ntfy",
     "last_failure":{"at":"2026-12-08T09:27:11.948350+01:00","detail":"Script timed out"},
     "latest_execution":{"id":"x","status":"completed","started_at":"2026-12-11T22:21:03.078033+01:00",
       "finished_at":"2026-12-11T22:21:09.737650+01:00","error":null,"delivery_outcome":"suppressed"},
     "live_execution":null,"champ_inconnu":{"a":1}}
    """
    private static let pausedJSON = """
    {"id":"918d5e28f2c7","name":"tache-b","prompt":"Fais un résumé","skills":["web","notes"],
     "schedule":{"kind":"cron","expr":"0 9 * * 1","display":"0 9 * * 1"},
     "repeat":{"times":5,"completed":2},"enabled":false,"state":"paused",
     "paused_at":"2026-12-01T10:00:00+01:00","paused_reason":null,
     "next_run_at":"2026-12-14T09:00:00+01:00","last_run_at":null,"last_status":null,"deliver":"local"}
    """

    // MARK: - Décodage

    func testDecodesRealShape() throws {
        let jobs = try CronDecoder.jobs(from: Data("{\"jobs\":[\(Self.jobJSON),\(Self.pausedJSON)]}".utf8))
        XCTAssertEqual(jobs.count, 2)
        let a = jobs[0]
        XCTAssertEqual(a.id, "164615960e4a")
        XCTAssertEqual(a.schedule.kind, .interval)
        XCTAssertEqual(a.schedule.minutes, 120)
        XCTAssertEqual(a.schedule.readable, "Toutes les 2 h")
        XCTAssertEqual(a.status, .active)
        XCTAssertEqual(a.lastStatus, "ok")
        XCTAssertEqual(a.repeatCompleted, 647)
        XCTAssertNil(a.repeatTimes)
        XCTAssertEqual(a.lastExecution?.status, "completed")
        XCTAssertEqual(a.lastExecution?.deliveryOutcome, "suppressed")
        XCTAssertFalse(a.isRunning)
        XCTAssertEqual(a.script, "mon-script.sh")
        // 2026-12-12T00:21:09.734961+01:00 = 2026-12-11T23:21:09.734Z
        let next = try XCTUnwrap(a.nextRun)
        XCTAssertEqual(next.timeIntervalSince1970,
                       ISO8601DateFormatter().date(from: "2026-12-11T23:21:09Z")!.timeIntervalSince1970, accuracy: 1)
        let b = jobs[1]
        XCTAssertEqual(b.status, .paused)
        XCTAssertTrue(b.isPaused)
        XCTAssertEqual(b.skills, ["web", "notes"])
        XCTAssertEqual(b.repeatTimes, 5)
        XCTAssertNil(b.lastRun)
        XCTAssertNil(b.lastStatus)
        XCTAssertEqual(b.schedule.readable, "Chaque lundi à 09:00")
    }

    func testDecodingToleratesMinimalAndOddJobs() throws {
        let json = #"{"jobs":[{"id":"aaaaaaaaaaaa"},{"name":"sans id"},{"id":"bbbbbbbbbbbb","schedule":"every 5m","skills":null,"repeat":null,"enabled":"oui"}]}"#
        let jobs = try CronDecoder.jobs(from: Data(json.utf8))
        XCTAssertEqual(jobs.map(\.id), ["aaaaaaaaaaaa", "bbbbbbbbbbbb"])
        XCTAssertEqual(jobs[0].displayName, "aaaaaaaaaaaa")
        XCTAssertEqual(jobs[0].status, .active)
        XCTAssertEqual(jobs[1].schedule.display, "every 5m")
        XCTAssertEqual(jobs[1].skills, [])
        XCTAssertEqual(try CronDecoder.jobs(from: Data("{}".utf8)), [])
        XCTAssertThrowsError(try CronDecoder.jobs(from: Data("[]".utf8)))
    }

    func testTerminalStatesCannotTogglePause() throws {
        let done = try XCTUnwrap(CronDecoder.job(from: ["id": "cccccccccccc", "state": "completed", "enabled": false]))
        XCTAssertEqual(done.status, .completed)
        XCTAssertFalse(done.canTogglePause)
        let failed = try XCTUnwrap(CronDecoder.job(from: ["id": "dddddddddddd", "state": "error"]))
        XCTAssertEqual(failed.status, .failed)
    }

    func testReadableSchedules() {
        func readable(_ expr: String) -> String { CronSchedule(kind: .cron, expression: expr, display: expr).readable }
        XCTAssertEqual(readable("*/30 * * * *"), "Toutes les 30 min")
        XCTAssertEqual(readable("30 4 3 * *"), "Le 3 de chaque mois à 04:30")
        XCTAssertEqual(readable("0 9 * * 1-5"), "Du lundi au vendredi à 09:00")
        XCTAssertEqual(readable("0 8 * * *"), "Tous les jours à 08:00")
        XCTAssertEqual(readable("0 9 1 6 *"), "0 9 1 6 *")
        XCTAssertEqual(CronSchedule(kind: .interval, minutes: 30, display: "every 30m").readable, "Toutes les 30 min")
        XCTAssertEqual(CronSchedule(kind: .interval, minutes: 1440, display: "").readable, "Tous les jours")
        XCTAssertEqual(CronSchedule(kind: .unknown, display: "bizarre").readable, "bizarre")
    }

    // MARK: - Endpoints

    private func lastRequest() throws -> URLRequest { try XCTUnwrap(CronStub.requests.last) }

    func testListRequestAsksForPausedJobs() async throws {
        CronStub.reset(body: "{\"jobs\":[\(Self.jobJSON)]}")
        let jobs = try await client.listCronJobs(configuration: configuration)
        XCTAssertEqual(jobs.count, 1)
        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/jobs")
        XCTAssertEqual(request.url?.query, "include_disabled=true")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
    }

    func testListUsesProfilePrefix() async throws {
        CronStub.reset(body: "{\"jobs\":[]}")
        var bot = configuration
        bot.profile = "atlas"
        _ = try await client.listCronJobs(configuration: bot)
        XCTAssertEqual(try lastRequest().url?.path, "/p/atlas/api/jobs")
    }

    func testGetJob() async throws {
        CronStub.reset(body: "{\"job\":\(Self.pausedJSON)}")
        let job = try await client.cronJob(id: "918d5e28f2c7", configuration: configuration)
        XCTAssertEqual(job.status, .paused)
        XCTAssertEqual(try lastRequest().httpMethod, "GET")
        XCTAssertEqual(try lastRequest().url?.path, "/api/jobs/918d5e28f2c7")
    }

    func testCreateJobBody() async throws {
        CronStub.reset(body: "{\"job\":\(Self.jobJSON)}")
        let job = try await client.createCronJob(
            name: "Résumé", schedule: "every 2h", prompt: "Fais le point", skills: ["web"],
            repeatCount: 3, configuration: configuration)
        XCTAssertEqual(job.id, "164615960e4a")
        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/jobs")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(CronStub.bodies.last.flatMap { $0 }.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["name"] as? String, "Résumé")
        XCTAssertEqual(body["schedule"] as? String, "every 2h")
        XCTAssertEqual(body["prompt"] as? String, "Fais le point")
        XCTAssertEqual(body["skills"] as? [String], ["web"])
        XCTAssertEqual(body["repeat"] as? Int, 3)
        XCTAssertNil(body["deliver"])
    }

    func testCreateOmitsEmptySkillsAndRepeat() async throws {
        CronStub.reset(body: "{\"job\":\(Self.jobJSON)}")
        _ = try await client.createCronJob(name: "N", schedule: "30m", prompt: "", configuration: configuration)
        let body = try XCTUnwrap(CronStub.bodies.last.flatMap { $0 }.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(Set(body.keys), ["name", "schedule", "prompt"])
    }

    func testUpdateJobSendsOnlyGivenFields() async throws {
        CronStub.reset(body: "{\"job\":\(Self.jobJSON)}")
        _ = try await client.updateCronJob(id: "164615960e4a", fields: ["name": "Autre"], configuration: configuration)
        let request = try lastRequest()
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertEqual(request.url?.path, "/api/jobs/164615960e4a")
        let body = try XCTUnwrap(CronStub.bodies.last.flatMap { $0 }.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body as? [String: String], ["name": "Autre"])
    }

    func testDeletePauseResumeRun() async throws {
        CronStub.reset(body: "{\"ok\":true}")
        try await client.deleteCronJob(id: "164615960e4a", configuration: configuration)
        XCTAssertEqual(try lastRequest().httpMethod, "DELETE")
        XCTAssertEqual(try lastRequest().url?.path, "/api/jobs/164615960e4a")

        CronStub.reset(body: "{\"job\":\(Self.pausedJSON)}")
        _ = try await client.pauseCronJob(id: "918d5e28f2c7", configuration: configuration)
        XCTAssertEqual(try lastRequest().httpMethod, "POST")
        XCTAssertEqual(try lastRequest().url?.path, "/api/jobs/918d5e28f2c7/pause")
        _ = try await client.resumeCronJob(id: "918d5e28f2c7", configuration: configuration)
        XCTAssertEqual(try lastRequest().url?.path, "/api/jobs/918d5e28f2c7/resume")
        _ = try await client.runCronJob(id: "918d5e28f2c7", configuration: configuration)
        XCTAssertEqual(try lastRequest().httpMethod, "POST")
        XCTAssertEqual(try lastRequest().url?.path, "/api/jobs/918d5e28f2c7/run")
    }

    // MARK: - Erreurs

    func testServerErrorsAreSurfacedVerbatim() async {
        let cases: [(Int, String, String)] = [
            (400, #"{"error":"Invalid schedule 'zzz'"}"#, "Invalid schedule 'zzz'"),
            (404, #"{"error":"Job not found"}"#, "Job not found"),
            (424, #"{"error":"Scheduler registration failed","job_id":"164615960e4a","job_saved":true}"#,
             "Scheduler registration failed"),
        ]
        for (status, body, expected) in cases {
            CronStub.reset(status: status, body: body)
            do {
                _ = try await client.pauseCronJob(id: "164615960e4a", configuration: configuration)
                XCTFail("devrait échouer (\(status))")
            } catch let HermesError.http(code, message) {
                XCTAssertEqual(code, status)
                XCTAssertEqual(message, expected)
            } catch {
                XCTFail("erreur inattendue \(error)")
            }
        }
    }

    func testUnauthorized() async {
        CronStub.reset(status: 401, body: #"{"error":"unauthorized"}"#)
        do {
            _ = try await client.listCronJobs(configuration: configuration)
            XCTFail("devrait échouer")
        } catch {
            XCTAssertEqual(error as? HermesError, .unauthorized)
        }
    }

    func testEnvelopeWithoutJobIsInvalid() async {
        CronStub.reset(body: "{}")
        do {
            _ = try await client.cronJob(id: "164615960e4a", configuration: configuration)
            XCTFail("devrait échouer")
        } catch {
            XCTAssertEqual(error as? HermesError, .invalidResponse)
        }
    }

    // MARK: - View model

    private func viewModel(profile: String? = nil) -> CronViewModel {
        CronViewModel(profile: profile, client: client, configure: { [configuration] profile in
            var config = configuration
            config.profile = profile
            return config
        })
    }

    func testViewModelLoadsSortsAndUsesProfile() async throws {
        CronStub.reset(body: "{\"jobs\":[\(Self.pausedJSON),\(Self.jobJSON)]}")
        let model = viewModel(profile: "atlas")
        await model.refresh()
        XCTAssertEqual(model.loadState, .loaded)
        // Active avant en pause.
        XCTAssertEqual(model.jobs.map(\.id), ["164615960e4a", "918d5e28f2c7"])
        XCTAssertEqual(try lastRequest().url?.path, "/p/atlas/api/jobs")
    }

    func testViewModelReportsLoadError() async {
        CronStub.reset(status: 500, body: #"{"error":"Cron module not available"}"#)
        let model = viewModel()
        await model.refresh()
        guard case let .failed(message) = model.loadState else { return XCTFail("état \(model.loadState)") }
        XCTAssertTrue(message.contains("Cron module not available"), message)
    }

    func testViewModelPauseResumeAndDelete() async throws {
        CronStub.reset(body: "{\"jobs\":[\(Self.jobJSON),\(Self.pausedJSON)]}")
        let model = viewModel()
        await model.refresh()
        let paused = try XCTUnwrap(model.job(id: "918d5e28f2c7"))
        CronStub.reset(body: "{\"job\":\(Self.pausedJSON.replacingOccurrences(of: "\"paused\"", with: "\"scheduled\"").replacingOccurrences(of: "\"enabled\":false", with: "\"enabled\":true").replacingOccurrences(of: "\"paused_at\":\"2026-12-01T10:00:00+01:00\"", with: "\"paused_at\":null"))}")
        await model.togglePause(paused)
        XCTAssertEqual(try lastRequest().url?.path, "/api/jobs/918d5e28f2c7/resume")
        XCTAssertEqual(model.job(id: "918d5e28f2c7")?.status, .active)

        CronStub.reset(body: "{\"ok\":true}")
        await model.delete(paused)
        XCTAssertNil(model.job(id: "918d5e28f2c7"))
        XCTAssertEqual(model.jobs.count, 1)
    }

    func testViewModelActionErrorKeepsList() async throws {
        CronStub.reset(body: "{\"jobs\":[\(Self.jobJSON)]}")
        let model = viewModel()
        await model.refresh()
        CronStub.reset(status: 404, body: #"{"error":"Job not found"}"#)
        await model.runNow(try XCTUnwrap(model.jobs.first))
        XCTAssertTrue(model.actionError?.contains("Job not found") == true)
        XCTAssertEqual(model.jobs.count, 1)
        XCTAssertNil(model.notice)
    }

    func testViewModelUpdateSendsOnlyChangedFields() async throws {
        CronStub.reset(body: "{\"jobs\":[\(Self.pausedJSON)]}")
        let model = viewModel()
        await model.refresh()
        let job = try XCTUnwrap(model.jobs.first)
        CronStub.reset(body: "{\"job\":\(Self.pausedJSON)}")
        let unchanged = await model.update(job, name: job.name, schedule: job.schedule.display, prompt: job.prompt)
        XCTAssertNotNil(unchanged)
        XCTAssertTrue(CronStub.requests.isEmpty, "aucun appel si rien n'a changé")
        _ = await model.update(job, name: "Nouveau nom", schedule: job.schedule.display, prompt: job.prompt)
        let body = try XCTUnwrap(CronStub.bodies.last.flatMap { $0 }.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body as? [String: String], ["name": "Nouveau nom"])
    }

    func testViewModelCreateSurfacesValidationError() async {
        CronStub.reset(status: 400, body: #"{"error":"Schedule is required"}"#)
        let model = viewModel()
        let created = await model.create(name: "N", schedule: " ", prompt: "")
        XCTAssertNil(created)
        XCTAssertTrue(model.actionError?.contains("Schedule is required") == true)
    }
}
