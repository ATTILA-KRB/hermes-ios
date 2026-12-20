import SwiftUI

/// Tâches planifiées d'un bot. À poser dans une `NavigationStack` existante.
struct CronJobsView: View {
    @State private var viewModel: CronViewModel
    @State private var showingEditor = false
    @State private var jobToRun: CronJob?
    @State private var jobToDelete: CronJob?

    init(profile: String?) {
        _viewModel = State(initialValue: CronViewModel(profile: profile))
    }

    init(viewModel: CronViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        content
            .navigationTitle("Tâches planifiées")
            .navigationBarTitleDisplayMode(.large)
            .background(Theme.stage.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingEditor = true } label: { Image(systemName: "plus") }
                        .tint(Theme.brandInk)
                        .accessibilityLabel("Nouvelle tâche planifiée")
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .task { await viewModel.refresh() }
            .refreshable { await viewModel.refresh() }
            .sheet(isPresented: $showingEditor) {
                CronJobEditor(viewModel: viewModel, job: nil)
            }
            .confirmationDialog("Exécuter maintenant ?", isPresented: Binding(
                get: { jobToRun != nil }, set: { if !$0 { jobToRun = nil } }), titleVisibility: .visible,
                presenting: jobToRun) { job in
                Button("Exécuter « \(job.displayName) »") { Task { await viewModel.runNow(job) } }
            } message: { _ in
                Text("La tâche démarre au prochain passage du planificateur du Mac, en plus de sa planification.")
            }
            .confirmationDialog("Supprimer cette tâche ?", isPresented: Binding(
                get: { jobToDelete != nil }, set: { if !$0 { jobToDelete = nil } }), titleVisibility: .visible,
                presenting: jobToDelete) { job in
                Button("Supprimer « \(job.displayName) »", role: .destructive) { Task { await viewModel.delete(job) } }
            } message: { _ in
                Text("La suppression est définitive.")
            }
            .alert("Action impossible", isPresented: Binding(
                get: { viewModel.actionError != nil }, set: { if !$0 { viewModel.actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(viewModel.actionError ?? "") }
            .alert("Fait", isPresented: Binding(
                get: { viewModel.notice != nil }, set: { if !$0 { viewModel.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(viewModel.notice ?? "") }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.loadState {
        case .idle, .loading:
            InlineLoading(text: "Chargement des tâches…")
                .frame(maxHeight: .infinity)
        case let .failed(message):
            EmptyState(symbol: "exclamationmark.triangle", title: "Tâches indisponibles", message: message) {
                Button("Réessayer") { Task { await viewModel.refresh() } }
                    .buttonStyle(.secondaryAction)
            }
            .frame(maxHeight: .infinity)
        case .loaded where viewModel.jobs.isEmpty:
            EmptyState(symbol: "clock.badge.questionmark", title: "Aucune tâche planifiée",
                       message: "Crée une tâche pour que le bot exécute un prompt à heure fixe ou à intervalle régulier.") {
                Button("Créer une tâche") { showingEditor = true }
                    .buttonStyle(.primaryAction)
            }
            .frame(maxHeight: .infinity)
        case .loaded:
            List {
                ForEach(viewModel.jobs) { job in
                    NavigationLink {
                        CronJobDetailView(viewModel: viewModel, jobID: job.id)
                    } label: {
                        CronJobRow(job: job)
                    }
                    .cardRow()
                    .swipeActions(edge: .trailing) {
                        Button("Supprimer", role: .destructive) { jobToDelete = job }
                        if job.canTogglePause {
                            Button(job.isPaused ? "Reprendre" : "Pause") { Task { await viewModel.togglePause(job) } }
                                .tint(Theme.brand)
                        }
                    }
                    .contextMenu {
                        if job.canTogglePause {
                            Button(job.isPaused ? "Reprendre" : "Mettre en pause",
                                   systemImage: job.isPaused ? "play" : "pause") {
                                Task { await viewModel.togglePause(job) }
                            }
                        }
                        Button("Exécuter maintenant", systemImage: "bolt") { jobToRun = job }
                        Button("Supprimer", systemImage: "trash", role: .destructive) { jobToDelete = job }
                    }
                    .disabled(viewModel.busyIDs.contains(job.id))
                }
            }
            .listStyle(.insetGrouped)
            .stagePage()
        }
    }
}

/// Repère d'état : le symbole a une forme propre et le texte le redit.
struct CronStatusLabel: View {
    let job: CronJob

    var body: some View {
        switch job.status {
        case .active: StatusChip(text: "Active", tone: .ok, symbol: "play.circle.fill")
        case .paused: StatusChip(text: "En pause", tone: .neutral, symbol: "pause.circle")
        case .completed: StatusChip(text: "Terminée", tone: .neutral, symbol: "checkmark.circle")
        case .failed: StatusChip(text: "En erreur", tone: .danger, symbol: "exclamationmark.octagon")
        }
    }
}

enum CronFormat {
    static func date(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()
            .locale(Locale(identifier: "fr_FR")))
    }

    /// « Réussie le … », « Échec le … » ou « Jamais exécutée ».
    static func lastResult(_ job: CronJob) -> String {
        guard job.lastRun != nil || job.lastStatus != nil else { return "Jamais exécutée" }
        let when = job.lastRun.map { " · " + date($0) } ?? ""
        switch job.lastStatus {
        case "ok": return "Dernier résultat : réussi" + when
        case "error": return "Dernier résultat : échec" + when
        default: return "Dernière exécution" + when
        }
    }
}

private struct CronJobRow: View {
    let job: CronJob

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(job.displayName).textRole(.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
                Spacer(minLength: 4)
                CronStatusLabel(job: job)
            }
            Text(job.schedule.readable).textRole(.meta).foregroundStyle(Theme.inkSecondary)
            if job.status == .active {
                Text("Prochaine : \(CronFormat.date(job.nextRun))").textRole(.meta).monospacedDigit()
                    .foregroundStyle(Theme.inkSecondary)
            }
            Text(CronFormat.lastResult(job))
                .textRole(.meta).monospacedDigit()
                .foregroundStyle(job.lastStatus == "error" ? Theme.danger : Theme.inkTertiary)
        }
        .padding(.vertical, 6)
        .frame(minHeight: Theme.target, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Détail : planification, prompt, skills, dernier résultat et historique exposé par le serveur.
struct CronJobDetailView: View {
    let viewModel: CronViewModel
    let jobID: String
    @Environment(\.dismiss) private var dismiss
    @State private var showingEditor = false
    @State private var confirmRun = false
    @State private var confirmDelete = false

    var body: some View {
        if let job = viewModel.job(id: jobID) {
            List {
                Section {
                    HStack {
                        Text(job.displayName).textRole(.sectionTitle).foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .bareRow()
                }
                Section {
                    HStack {
                        Text("État").textRole(.ui).foregroundStyle(Theme.ink)
                        Spacer(minLength: 8)
                        CronStatusLabel(job: job)
                    }
                    .frame(minHeight: Theme.target)
                    .accessibilityElement(children: .combine)
                    .cardRow()
                    InfoRow("Planification", job.schedule.readable).cardRow()
                    if job.schedule.readable != job.schedule.display, !job.schedule.display.isEmpty {
                        InfoRow("Expression", job.schedule.display, mono: true).cardRow()
                    }
                    if job.status == .active { InfoRow("Prochaine exécution", CronFormat.date(job.nextRun)).cardRow() }
                    if let reason = job.pausedReason, job.isPaused { InfoRow("Raison de la pause", reason).cardRow() }
                } header: { SectionLabel("Planification") }
                Section {
                    if job.prompt.isEmpty {
                        Text(job.script.map { "Tâche sans agent : exécute le script « \($0) »." } ?? "Aucun prompt.")
                            .textRole(.ui).foregroundStyle(Theme.inkSecondary).cardRow()
                    } else {
                        Text(job.prompt).textRole(.body).foregroundStyle(Theme.ink).textSelection(.enabled).cardRow()
                    }
                } header: { SectionLabel("Prompt") }
                if !job.skills.isEmpty {
                    Section {
                        ForEach(job.skills, id: \.self) { Text($0).textRole(.ui).foregroundStyle(Theme.ink).cardRow() }
                    } header: { SectionLabel("Skills") }
                }
                Section {
                    InfoRow("Dernier résultat", CronFormat.lastResult(job)
                        .replacingOccurrences(of: "Dernier résultat : ", with: "")).cardRow()
                    if let error = job.lastError {
                        Text(error).textRole(.meta).foregroundStyle(Theme.danger).textSelection(.enabled).cardRow()
                    }
                    if let execution = job.lastExecution {
                        if let status = execution.status { InfoRow("Dernière passe", status).cardRow() }
                        if let started = execution.startedAt { InfoRow("Début", CronFormat.date(started)).cardRow() }
                        if let finished = execution.finishedAt { InfoRow("Fin", CronFormat.date(finished)).cardRow() }
                        if let outcome = execution.deliveryOutcome { InfoRow("Livraison", outcome).cardRow() }
                        if let error = execution.error {
                            Text(error).textRole(.meta).foregroundStyle(Theme.danger).textSelection(.enabled).cardRow()
                        }
                    }
                    InfoRow("Exécutions", job.repeatTimes.map { "\(job.repeatCompleted) sur \($0)" }
                        ?? "\(job.repeatCompleted)").cardRow()
                    if job.failureStreak > 0 { InfoRow("Échecs consécutifs", "\(job.failureStreak)").cardRow() }
                    if let detail = job.lastFailureDetail {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Dernier échec" + (job.lastFailureAt.map { " · " + CronFormat.date($0) } ?? ""))
                                .textRole(.meta).foregroundStyle(Theme.inkSecondary)
                            Text(detail).textRole(.ui).foregroundStyle(Theme.ink).textSelection(.enabled)
                        }
                        .cardRow()
                    }
                    if let deliver = job.deliver { InfoRow("Livraison vers", deliver).cardRow() }
                } header: { SectionLabel("Historique") }
                Section {
                    Button { confirmRun = true } label: {
                        Label("Exécuter maintenant", systemImage: "bolt").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primaryAction).actionRow()
                    if job.canTogglePause {
                        Button {
                            Task { await viewModel.togglePause(job) }
                        } label: {
                            Label(job.isPaused ? "Reprendre" : "Mettre en pause",
                                  systemImage: job.isPaused ? "play" : "pause").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.secondaryAction).actionRow()
                    }
                    Button { confirmDelete = true } label: {
                        Label("Supprimer", systemImage: "trash").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.dangerAction).actionRow()
                }
                .disabled(viewModel.busyIDs.contains(job.id))
            }
            .listStyle(.insetGrouped)
            .stagePage()
            .navigationTitle(job.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Modifier") { showingEditor = true }.frame(minHeight: 44)
                }
            }
            .refreshable { await viewModel.refresh() }
            .sheet(isPresented: $showingEditor) { CronJobEditor(viewModel: viewModel, job: job) }
            .confirmationDialog("Exécuter maintenant ?", isPresented: $confirmRun, titleVisibility: .visible) {
                Button("Exécuter") { Task { await viewModel.runNow(job) } }
            } message: {
                Text("La tâche démarre au prochain passage du planificateur du Mac, en plus de sa planification.")
            }
            .confirmationDialog("Supprimer cette tâche ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    Task { await viewModel.delete(job); if viewModel.job(id: jobID) == nil { dismiss() } }
                }
            } message: { Text("La suppression est définitive.") }
            .alert("Action impossible", isPresented: Binding(
                get: { viewModel.actionError != nil }, set: { if !$0 { viewModel.actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(viewModel.actionError ?? "") }
            .alert("Fait", isPresented: Binding(
                get: { viewModel.notice != nil }, set: { if !$0 { viewModel.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(viewModel.notice ?? "") }
        } else {
            EmptyState(symbol: "questionmark.folder", title: "Tâche introuvable",
                       message: "Elle a été supprimée ou la liste n’est plus à jour.")
                .frame(maxHeight: .infinity).background(Theme.stage.ignoresSafeArea())
        }
    }
}

/// Création (`job == nil`) ou modification d'une tâche.
struct CronJobEditor: View {
    let viewModel: CronViewModel
    let job: CronJob?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var schedule = ""
    @State private var prompt = ""
    @State private var isSaving = false
    @State private var loaded = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !schedule.trimmingCharacters(in: .whitespaces).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Résumé du matin", text: $name).textRole(.body).cardRow()
                } header: { SectionLabel("Nom") }
                Section {
                    TextField("every 2h", text: $schedule)
                        .textRole(.body)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .cardRow()
                } header: {
                    SectionLabel("Planification")
                } footer: {
                    Text("""
                    Exemples : « 30m » ou « every 2h » (toutes les 30 min, toutes les 2 h), \
                    « 0 9 * * 1-5 » (en semaine à 9 h), « every monday 9am », \
                    « in 30m » (une seule fois), « 2026-03-01T09:00 » (à une date précise).
                    """)
                    .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }
                Section {
                    TextEditor(text: $prompt).frame(minHeight: 140)
                        .textRole(.body)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Prompt")
                        .cardRow()
                } header: { SectionLabel("Prompt") }
                if let error = viewModel.actionError {
                    Section { Text(error).textRole(.meta).foregroundStyle(Theme.danger).textSelection(.enabled).cardRow() }
                }
            }
            .stagePage()
            .navigationTitle(job == nil ? "Nouvelle tâche" : "Modifier la tâche")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { viewModel.actionError = nil; dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(job == nil ? "Créer" : "Enregistrer") { Task { await save() } }
                        .disabled(!canSave)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                viewModel.actionError = nil
                if let job { name = job.name; schedule = job.schedule.display; prompt = job.prompt }
            }
        }
        .tint(Theme.brandInk)
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let cleanName = name.trimmingCharacters(in: .whitespaces)
        let cleanSchedule = schedule.trimmingCharacters(in: .whitespaces)
        let saved: CronJob?
        if let job {
            saved = await viewModel.update(job, name: cleanName, schedule: cleanSchedule, prompt: prompt)
        } else {
            saved = await viewModel.create(name: cleanName, schedule: cleanSchedule, prompt: prompt)
        }
        if saved != nil { dismiss() }
    }
}
