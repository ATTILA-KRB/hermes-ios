import Foundation
import Observation

/// Liste et actions des tâches planifiées d'un bot (`profile` nil = bot principal).
@MainActor
@Observable
final class CronViewModel {
    enum LoadState: Equatable {
        case idle, loading, loaded
        case failed(String)
    }

    private(set) var jobs: [CronJob] = []
    private(set) var loadState: LoadState = .idle
    /// Identifiants des tâches dont une action est en cours (bouton désactivé).
    private(set) var busyIDs: Set<String> = []
    /// Erreur de la dernière action, telle que le serveur l'a donnée.
    var actionError: String?
    /// Message de réussite bref (ex. « Exécution programmée »).
    var notice: String?

    let profile: String?
    @ObservationIgnored private let client: HermesAPIClient
    @ObservationIgnored private let configure: (String?) throws -> HermesConfiguration

    init(profile: String?, client: HermesAPIClient = HermesAPIClient(),
         configure: @escaping (String?) throws -> HermesConfiguration = { try AppSettings.configuration(profile: $0) }) {
        self.profile = profile
        self.client = client
        self.configure = configure
    }

    private func configuration() throws -> HermesConfiguration { try configure(profile) }

    /// Recharge la liste. Garde l'ancienne liste affichée si l'actualisation échoue après un premier chargement.
    func refresh() async {
        if jobs.isEmpty { loadState = .loading }
        do {
            let fetched = try await client.listCronJobs(configuration: try configuration())
            jobs = Self.sorted(fetched)
            loadState = .loaded
        } catch is CancellationError {
            if loadState == .loading { loadState = .idle }
        } catch {
            if jobs.isEmpty || loadState == .loading {
                loadState = .failed(HermesError.describe(error))
            } else {
                actionError = HermesError.describe(error)
            }
        }
    }

    /// Actives d'abord (par prochaine exécution), puis en pause, puis terminées.
    static func sorted(_ jobs: [CronJob]) -> [CronJob] {
        func rank(_ job: CronJob) -> Int {
            switch job.status { case .active: 0; case .failed: 1; case .paused: 2; case .completed: 3 }
        }
        return jobs.sorted {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            switch ($0.nextRun, $1.nextRun) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
        }
    }

    func togglePause(_ job: CronJob) async {
        await perform(job.id) { client, config in
            job.isPaused
                ? try await client.resumeCronJob(id: job.id, configuration: config)
                : try await client.pauseCronJob(id: job.id, configuration: config)
        }
    }

    func runNow(_ job: CronJob) async {
        await perform(job.id, notice: "Exécution programmée : elle démarre au prochain passage du planificateur.") {
            try await $0.runCronJob(id: job.id, configuration: $1)
        }
    }

    func delete(_ job: CronJob) async {
        guard !busyIDs.contains(job.id) else { return }
        busyIDs.insert(job.id)
        defer { busyIDs.remove(job.id) }
        do {
            try await client.deleteCronJob(id: job.id, configuration: try configuration())
            jobs.removeAll { $0.id == job.id }
        } catch {
            actionError = HermesError.describe(error)
        }
    }

    /// Crée la tâche ; renvoie nil et pose `actionError` en cas d'échec.
    func create(name: String, schedule: String, prompt: String) async -> CronJob? {
        do {
            let job = try await client.createCronJob(
                name: name, schedule: schedule, prompt: prompt, configuration: try configuration())
            jobs = Self.sorted(jobs.filter { $0.id != job.id } + [job])
            return job
        } catch {
            actionError = HermesError.describe(error)
            return nil
        }
    }

    /// Ne modifie que les champs changés. Renvoie la tâche mise à jour, ou nil (erreur dans `actionError`).
    func update(_ job: CronJob, name: String, schedule: String, prompt: String) async -> CronJob? {
        var fields: [String: Any] = [:]
        if name != job.name { fields["name"] = name }
        if schedule != job.schedule.display { fields["schedule"] = schedule }
        if prompt != job.prompt { fields["prompt"] = prompt }
        guard !fields.isEmpty else { return job }
        do {
            let updated = try await client.updateCronJob(id: job.id, fields: fields, configuration: try configuration())
            replace(updated)
            return updated
        } catch {
            actionError = HermesError.describe(error)
            return nil
        }
    }

    private func perform(_ id: String, notice message: String? = nil,
                         _ action: (HermesAPIClient, HermesConfiguration) async throws -> CronJob) async {
        guard !busyIDs.contains(id) else { return }
        busyIDs.insert(id)
        defer { busyIDs.remove(id) }
        do {
            replace(try await action(client, try configuration()))
            notice = message
        } catch {
            actionError = HermesError.describe(error)
        }
    }

    private func replace(_ job: CronJob) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.append(job)
        }
        jobs = Self.sorted(jobs)
    }

    func job(id: String) -> CronJob? { jobs.first { $0.id == id } }
}
