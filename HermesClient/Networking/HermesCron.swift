import Foundation

// Tâches planifiées du Mac (`/api/jobs`, module `cron` du gateway).
//
// Forme observée (GET /api/jobs?include_disabled=true, noms et prompts remplacés) :
//   {"jobs":[{
//     "id":"0123456789ab",                       // [a-f0-9]{12}
//     "name":"nom-de-la-tache", "prompt":"", "skills":[], "skill":null,
//     "model":null, "provider":null, "script":"mon-script.sh", "no_agent":true,
//     "schedule":{"kind":"interval","minutes":120,"display":"every 120m"},
//        // ou {"kind":"cron","expr":"0 9 * * 1","display":"0 9 * * 1"}
//        // ou {"kind":"once","run_at":"2026-01-01T09:00:00+01:00","display":"once at 2026-01-01 09:00"}
//     "schedule_display":"every 120m",
//     "repeat":{"times":null,"completed":647},   // times nul = sans limite
//     "enabled":true, "state":"scheduled",       // "paused" (enabled=false, paused_at renseigné), "completed", "error"
//     "paused_at":null, "paused_reason":null,
//     "created_at":"2026-09-04T00:55:55.935588+02:00",   // ISO 8601, microsecondes + décalage
//     "next_run_at":"2026-12-12T00:21:09.734961+01:00",
//     "last_run_at":"2026-12-11T22:21:09.734961+01:00",
//     "last_status":"ok", "last_error":null,     // last_status : "ok" | "error" | null
//     "last_delivery_error":null, "failure_streak":0,
//     "deliver":"ntfy",                          // « local », « all », « origin » ou une liste séparée par des virgules
//     "last_run_silent":true,
//     "last_failure":{"at":"…","detail":"…"},
//     "last_dispatch":{"scheduled_at":"…","dispatched_at":"…","lateness_seconds":38.5,"kind":"on_time"},
//     "latest_execution":{"id":"…","status":"completed","started_at":"…","finished_at":"…",
//                         "error":null,"delivery_outcome":"suppressed"},
//     "live_execution":null                       // renseigné pendant une exécution
//   }]}
// Sans `include_disabled=true`, le serveur n'envoie PAS les tâches en pause : l'app le demande.
// Erreurs : 400 `{"error":"…"}` (valeur refusée), 404 `{"error":"Job not found"}`,
// 424 `{"error":"…","job_saved":true,…}` (tâche enregistrée mais planificateur non joint),
// 501 module cron absent. `HermesAPIClient.validate` en tire le message `error` tel quel.

/// Planification d'une tâche (`schedule`).
struct CronSchedule: Equatable {
    enum Kind: String { case interval, cron, once, unknown }
    var kind: Kind
    var minutes: Int?
    var expression: String?
    var runAt: Date?
    /// Libellé brut du serveur (`display`), toujours disponible en dernier recours.
    var display: String

    /// Planification en français : « Toutes les 2 h », « Chaque lundi à 09:00 »…
    /// Les expressions non reconnues restent telles que le serveur les affiche.
    var readable: String {
        switch kind {
        case .interval:
            guard let minutes, minutes > 0 else { return display }
            if minutes % 1440 == 0 { return minutes == 1440 ? "Tous les jours" : "Tous les \(minutes / 1440) jours" }
            if minutes % 60 == 0 { return minutes == 60 ? "Toutes les heures" : "Toutes les \(minutes / 60) h" }
            return "Toutes les \(minutes) min"
        case .cron:
            return Self.readableCron(expression ?? display) ?? display
        case .once:
            if let runAt {
                return "Une fois, le " + runAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()
                    .locale(Locale(identifier: "fr_FR")))
            }
            return display
        case .unknown:
            return display
        }
    }

    private static let days = ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]

    /// Cas courants d'une expression à 5 champs ; `nil` pour le reste.
    static func readableCron(_ expression: String) -> String? {
        let parts = expression.split(separator: " ").map(String.init)
        guard parts.count == 5 else { return nil }
        let (minute, hour, dom, month, dow) = (parts[0], parts[1], parts[2], parts[3], parts[4])
        func time() -> String? {
            guard let h = Int(hour), let m = Int(minute), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
            return String(format: "%02d:%02d", h, m)
        }
        if hour == "*", dom == "*", month == "*", dow == "*" {
            if minute == "*" { return "Toutes les minutes" }
            if minute.hasPrefix("*/"), let n = Int(minute.dropFirst(2)), n > 0 { return "Toutes les \(n) min" }
            if let m = Int(minute), (0..<60).contains(m) { return m == 0 ? "Toutes les heures" : "Toutes les heures, à la minute \(m)" }
            return nil
        }
        guard let at = time() else { return nil }
        if dom == "*", month == "*", dow == "*" { return "Tous les jours à \(at)" }
        if dom == "*", month == "*" {
            if dow == "1-5" { return "Du lundi au vendredi à \(at)" }
            if let d = Int(dow), (0...7).contains(d) { return "Chaque \(days[d]) à \(at)" }
            return nil
        }
        if month == "*", dow == "*", let d = Int(dom), (1...31).contains(d) {
            return d == 1 ? "Le 1er de chaque mois à \(at)" : "Le \(d) de chaque mois à \(at)"
        }
        return nil
    }
}

/// Dernière exécution connue (`latest_execution`), seul historique exposé par l'API.
struct CronExecution: Equatable {
    var status: String?
    var startedAt: Date?
    var finishedAt: Date?
    var error: String?
    var deliveryOutcome: String?
}

/// Tâche planifiée. Décodage tolérant : seul `id` est exigé, tout le reste a une valeur par défaut.
struct CronJob: Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var prompt: String
    var skills: [String]
    var schedule: CronSchedule
    var enabled: Bool
    /// `scheduled`, `paused`, `completed`, `error`…
    var state: String
    var pausedAt: Date?
    var pausedReason: String?
    var nextRun: Date?
    var lastRun: Date?
    /// `ok`, `error` ou nil (jamais exécutée).
    var lastStatus: String?
    var lastError: String?
    var deliver: String?
    var repeatTimes: Int?
    var repeatCompleted: Int
    var failureStreak: Int
    var script: String?
    var noAgent: Bool
    var isRunning: Bool
    var lastExecution: CronExecution?
    var lastFailureDetail: String?
    var lastFailureAt: Date?

    static func == (lhs: CronJob, rhs: CronJob) -> Bool { lhs.id == rhs.id && lhs.state == rhs.state
        && lhs.name == rhs.name && lhs.prompt == rhs.prompt && lhs.schedule == rhs.schedule
        && lhs.nextRun == rhs.nextRun && lhs.lastRun == rhs.lastRun && lhs.lastStatus == rhs.lastStatus }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    enum Status { case active, paused, completed, failed }

    var status: Status {
        if state == "paused" || (!enabled && pausedAt != nil) { return .paused }
        if state == "completed" { return .completed }
        if state == "error" { return .failed }
        return .active
    }

    var isPaused: Bool { status == .paused }
    /// Pause impossible sur une tâche terminée (le serveur refuse).
    var canTogglePause: Bool { status == .active || status == .paused }

    /// Nom affiché : nom du serveur, sinon début du prompt, sinon identifiant.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let firstLine = prompt.split(separator: "\n").first.map(String.init) ?? ""
        return firstLine.isEmpty ? id : String(firstLine.prefix(60))
    }
}

enum CronDecoder {
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()

    /// Date ISO 8601 du serveur (avec ou sans fraction de seconde, avec décalage).
    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        if let date = fractional.date(from: text) ?? plain.date(from: text) { return date }
        // Python écrit 6 chiffres de fraction et parfois aucun décalage.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func jobs(from data: Data) throws -> [CronJob] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HermesError.invalidResponse
        }
        let items = root["jobs"] as? [[String: Any]] ?? []
        return items.compactMap(job(from:))
    }

    /// `{"job": {…}}` (création, lecture, mise à jour, pause, reprise, exécution).
    static func job(fromEnvelope data: Data) throws -> CronJob {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dict = root["job"] as? [String: Any], let job = job(from: dict)
        else { throw HermesError.invalidResponse }
        return job
    }

    static func job(from dict: [String: Any]) -> CronJob? {
        guard let id = dict["id"] as? String, !id.isEmpty else { return nil }
        let scheduleDict = dict["schedule"] as? [String: Any] ?? [:]
        let display = (scheduleDict["display"] as? String) ?? (dict["schedule_display"] as? String)
            ?? (dict["schedule"] as? String) ?? ""
        let schedule = CronSchedule(
            kind: CronSchedule.Kind(rawValue: scheduleDict["kind"] as? String ?? "") ?? .unknown,
            minutes: int(scheduleDict["minutes"]),
            expression: scheduleDict["expr"] as? String,
            runAt: date(scheduleDict["run_at"]),
            display: display)
        let repeatDict = dict["repeat"] as? [String: Any] ?? [:]
        var execution: CronExecution?
        if let raw = dict["latest_execution"] as? [String: Any] {
            execution = CronExecution(
                status: raw["status"] as? String, startedAt: date(raw["started_at"]),
                finishedAt: date(raw["finished_at"]), error: raw["error"] as? String,
                deliveryOutcome: raw["delivery_outcome"] as? String)
        }
        let failure = dict["last_failure"] as? [String: Any]
        let skills = (dict["skills"] as? [Any])?.compactMap { $0 as? String }
            ?? (dict["skill"] as? String).map { [$0] } ?? []
        return CronJob(
            id: id,
            name: dict["name"] as? String ?? "",
            prompt: dict["prompt"] as? String ?? "",
            skills: skills,
            schedule: schedule,
            enabled: dict["enabled"] as? Bool ?? true,
            state: dict["state"] as? String ?? "scheduled",
            pausedAt: date(dict["paused_at"]),
            pausedReason: dict["paused_reason"] as? String,
            nextRun: date(dict["next_run_at"]),
            lastRun: date(dict["last_run_at"]),
            lastStatus: dict["last_status"] as? String,
            lastError: dict["last_error"] as? String,
            deliver: dict["deliver"] as? String,
            repeatTimes: int(repeatDict["times"]),
            repeatCompleted: int(repeatDict["completed"]) ?? 0,
            failureStreak: int(dict["failure_streak"]) ?? 0,
            script: dict["script"] as? String,
            noAgent: dict["no_agent"] as? Bool ?? false,
            isRunning: !(dict["live_execution"] is NSNull) && dict["live_execution"] != nil,
            lastExecution: execution,
            lastFailureDetail: failure?["detail"] as? String,
            lastFailureAt: date(failure?["at"]))
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, !(value is Bool) { return number.intValue }
        return nil
    }
}

extension HermesAPIClient {
    /// Toutes les tâches, y compris celles en pause (`include_disabled=true`).
    func listCronJobs(configuration: HermesConfiguration) async throws -> [CronJob] {
        var components = URLComponents(
            url: configuration.apiRoot.appendingPathComponent("api/jobs"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "include_disabled", value: "true")]
        guard let url = components?.url else { throw HermesError.invalidBaseURL }
        var request = makeRequest(configuration: configuration, url: url)
        request.timeoutInterval = 20
        let data = try await cronSend(request)
        return try CronDecoder.jobs(from: data)
    }

    func cronJob(id: String, configuration: HermesConfiguration) async throws -> CronJob {
        var request = makeRequest(configuration: configuration, path: "api/jobs/\(id)")
        request.timeoutInterval = 20
        return try CronDecoder.job(fromEnvelope: try await cronSend(request))
    }

    /// `repeat` : nombre d'exécutions avant arrêt (nil = sans limite). `deliver` : « local » par défaut côté serveur.
    func createCronJob(name: String, schedule: String, prompt: String, skills: [String] = [],
                       repeatCount: Int? = nil, deliver: String? = nil,
                       configuration: HermesConfiguration) async throws -> CronJob {
        var body: [String: Any] = ["name": name, "schedule": schedule, "prompt": prompt]
        if !skills.isEmpty { body["skills"] = skills }
        if let repeatCount { body["repeat"] = repeatCount }
        if let deliver { body["deliver"] = deliver }
        return try CronDecoder.job(fromEnvelope: try await cronSend(
            cronRequest("api/jobs", method: "POST", body: body, configuration: configuration)))
    }

    /// Champs autorisés par le serveur : name, schedule, prompt, deliver, skills, skill, repeat, enabled, timezone.
    func updateCronJob(id: String, fields: [String: Any], configuration: HermesConfiguration) async throws -> CronJob {
        try CronDecoder.job(fromEnvelope: try await cronSend(
            cronRequest("api/jobs/\(id)", method: "PATCH", body: fields, configuration: configuration)))
    }

    func deleteCronJob(id: String, configuration: HermesConfiguration) async throws {
        _ = try await cronSend(cronRequest("api/jobs/\(id)", method: "DELETE", body: nil, configuration: configuration))
    }

    func pauseCronJob(id: String, configuration: HermesConfiguration) async throws -> CronJob {
        try CronDecoder.job(fromEnvelope: try await cronSend(
            cronRequest("api/jobs/\(id)/pause", method: "POST", body: nil, configuration: configuration)))
    }

    func resumeCronJob(id: String, configuration: HermesConfiguration) async throws -> CronJob {
        try CronDecoder.job(fromEnvelope: try await cronSend(
            cronRequest("api/jobs/\(id)/resume", method: "POST", body: nil, configuration: configuration)))
    }

    /// Programme l'exécution au prochain tick du planificateur (pas de résultat immédiat).
    func runCronJob(id: String, configuration: HermesConfiguration) async throws -> CronJob {
        try CronDecoder.job(fromEnvelope: try await cronSend(
            cronRequest("api/jobs/\(id)/run", method: "POST", body: nil, configuration: configuration)))
    }

    private func cronRequest(_ path: String, method: String, body: [String: Any]?,
                             configuration: HermesConfiguration) throws -> URLRequest {
        var request = makeRequest(configuration: configuration, path: path)
        request.httpMethod = method
        request.timeoutInterval = 20
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func cronSend(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try Self.validate(response, body: data)
        return data
    }
}
