import SwiftUI

// Ecrans « capacites » du Mac, en lecture seule, sur l'API principale (aucun jeton de gestion).
// Chacun s'insere dans une NavigationStack existante et prend le profil (bot) vise, nil = bot principal.

/// Etat charge / en echec commun aux quatre ecrans.
private struct PhaseBanner: View {
    let phase: CapabilitiesViewModel.Phase
    let isEmpty: Bool
    let emptyText: LocalizedStringKey
    let retry: () async -> Void

    var body: some View {
        switch phase {
        case .idle, .loading:
            if isEmpty {
                InlineLoading(text: "Chargement…").bareRow()
            }
        case let .failed(message):
            EmptyState(symbol: "exclamationmark.triangle", title: "Chargement impossible", message: message) {
                Button("Réessayer") { Task { await retry() } }
                    .buttonStyle(.secondaryAction)
            }
            .bareRow()
        case .loaded:
            if isEmpty {
                Text(emptyText).textRole(.ui).foregroundStyle(Theme.inkSecondary)
                    .frame(maxWidth: .infinity, minHeight: Theme.target)
                    .multilineTextAlignment(.center)
                    .bareRow()
            }
        }
    }
}

/// Titre de la page quand la vue est presentee seule (feuille de choix du modele) ; a la racine de
/// la page « Capacites », c'est la page qui pose le titre.
private struct StandaloneTitle: ViewModifier {
    let title: LocalizedStringKey
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}

// MARK: - Skills

struct SkillsView: View {
    @State private var model: CapabilitiesViewModel
    @State private var query = ""

    init(profile: String?) { _model = State(initialValue: CapabilitiesViewModel(profile: profile)) }

    private var groups: [(category: String, skills: [CapabilitySkill])] {
        CapabilitySkill.grouped(model.skills, query: query)
    }

    var body: some View {
        List {
            PhaseBanner(phase: model.skillsPhase, isEmpty: groups.isEmpty,
                        emptyText: query.isEmpty ? "Aucune skill installée." : "Aucune skill ne correspond.",
                        retry: model.loadSkills)
            ForEach(groups, id: \.category) { group in
                Section {
                    ForEach(group.skills) { skill in
                        NavigationLink(value: skill) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(skill.name).textRole(.uiStrong).foregroundStyle(Theme.ink)
                                if !skill.description.isEmpty {
                                    Text(skill.description).textRole(.meta).foregroundStyle(Theme.inkSecondary).lineLimit(2)
                                }
                            }
                            .padding(.vertical, 4)
                            .frame(minHeight: Theme.target, alignment: .leading)
                        }
                        .cardRow()
                    }
                } header: { SectionLabel(group.category) }
            }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .navigationDestination(for: CapabilitySkill.self) { SkillDetailView(skill: $0) }
        .searchable(text: $query, prompt: "Rechercher une skill")
        .refreshable { await model.loadSkills() }
        .task { await model.loadSkills() }
    }
}

struct SkillDetailView: View {
    let skill: CapabilitySkill

    var body: some View {
        List {
            Section {
                InfoRow("Nom", skill.name, mono: true).cardRow()
                InfoRow("Catégorie", skill.category ?? "Aucune").cardRow()
            } header: { SectionLabel("Skill") }
            Section {
                Text(skill.description.isEmpty ? "Aucune description." : skill.description)
                    .textRole(.body).foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .cardRow()
            } header: { SectionLabel("Description") }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .navigationTitle(skill.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Outils

struct ToolsetsView: View {
    @State private var model: CapabilitiesViewModel

    init(profile: String?) { _model = State(initialValue: CapabilitiesViewModel(profile: profile)) }

    var body: some View {
        List {
            PhaseBanner(phase: model.toolsetsPhase, isEmpty: model.toolsets.isEmpty,
                        emptyText: "Aucun outil exposé.", retry: model.loadToolsets)
            ForEach(model.toolsets) { toolset in
                Section {
                    ForEach(toolset.tools, id: \.self) { tool in
                        Text(tool).font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity, minHeight: Theme.target - 14, alignment: .leading)
                            .cardRow()
                    }
                    if toolset.tools.isEmpty {
                        Text("Aucun outil.").textRole(.ui).foregroundStyle(Theme.inkSecondary).cardRow()
                    }
                } header: {
                    ToolsetHeader(toolset: toolset)
                }
            }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .refreshable { await model.loadToolsets() }
        .task { await model.loadToolsets() }
    }
}

private struct ToolsetHeader: View {
    let toolset: CapabilityToolset

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(toolset.displayName)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { chips }
                VStack(alignment: .leading, spacing: 6) { chips }
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var chips: some View {
        FlagLabel(on: toolset.enabled, onText: "Activé", offText: "Désactivé")
        FlagLabel(on: toolset.configured, onText: "Configuré", offText: "Non configuré")
    }
}

/// Etat binaire : le symbole (plein / vide) et le texte portent le sens ; la teinte confirme seulement.
private struct FlagLabel: View {
    let on: Bool
    let onText: String
    let offText: String

    var body: some View {
        StatusChip(text: on ? onText : offText, tone: on ? .ok : .neutral,
                   symbol: on ? "checkmark.circle.fill" : "circle")
    }
}

// MARK: - Modeles

struct ModelOptionsView: View {
    @State private var model: CapabilitiesViewModel
    @State private var query = ""
    @State private var showAll = false
    /// Appele avec (fournisseur, modele) quand l'utilisateur en choisit un ; nil = consultation seule.
    var onPick: ((String, String) -> Void)?
    /// Choix actuel de l'app (fournisseur nil = raccourci) : repere a la place du modele courant du Mac.
    var selected: (provider: String?, model: String)?

    init(profile: String?, selected: (provider: String?, model: String)? = nil,
         onPick: ((String, String) -> Void)? = nil) {
        self.selected = selected
        _model = State(initialValue: CapabilitiesViewModel(profile: profile))
        self.onPick = onPick
    }

    private var providers: [ModelProvider] {
        model.modelOptions?.visibleProviders(showAll: showAll, query: query) ?? []
    }

    private func isSelected(provider: String, _ name: String) -> Bool {
        if let selected { return selected.provider == provider && selected.model == name }
        return model.modelOptions?.isCurrent(provider: provider, model: name) ?? false
    }

    var body: some View {
        List {
            Section {
                Toggle("Afficher tous les fournisseurs", isOn: $showAll)
                    .textRole(.ui).foregroundStyle(Theme.ink)
                    .tint(Theme.brand)
                    .frame(minHeight: Theme.target)
                    .cardRow()
                if let current = model.modelOptions?.currentModel {
                    InfoRow("Modèle courant", current, mono: true).cardRow()
                }
            }
            PhaseBanner(phase: model.modelsPhase, isEmpty: providers.isEmpty,
                        emptyText: "Aucun modèle ne correspond.", retry: model.loadModelOptions)
            ForEach(providers) { provider in
                Section {
                    if let warning = provider.warning, !provider.authenticated {
                        NoticeStrip(text: warning).bareRow()
                    }
                    ForEach(provider.models, id: \.self) { name in
                        ModelRow(name: name,
                                 isCurrent: isSelected(provider: provider.slug, name),
                                 pick: onPick.map { handler in { handler(provider.slug, name) } })
                            .cardRow()
                    }
                } header: {
                    HStack(spacing: 8) {
                        SectionLabel(provider.name)
                        if !provider.authenticated { StatusChip(text: "non connecté", tone: .caution) }
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .modifier(StandaloneTitle(title: "Modèles", enabled: onPick != nil))
        .searchable(text: $query, prompt: "Rechercher un modèle")
        .refreshable { await model.loadModelOptions() }
        .task { await model.loadModelOptions() }
    }
}

private struct ModelRow: View {
    let name: String
    let isCurrent: Bool
    let pick: (() -> Void)?

    private var content: some View {
        HStack(spacing: 8) {
            Text(name).font(.system(.callout, design: .monospaced)).foregroundStyle(Theme.ink)
                .fontWeight(isCurrent ? .semibold : .regular)
            Spacer(minLength: 8)
            if isCurrent {
                Label("Actuel", systemImage: "checkmark").textRole(.caption).foregroundStyle(Theme.brandInk)
            }
        }
        .frame(minHeight: Theme.target)
        .contentShape(Rectangle())
    }

    var body: some View {
        if let pick {
            Button(action: pick) { content }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
        } else {
            content.accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Etat du Mac

struct MacStatusView: View {
    @State private var model: CapabilitiesViewModel

    init(profile: String?) { _model = State(initialValue: CapabilitiesViewModel(profile: profile)) }

    var body: some View {
        List {
            PhaseBanner(phase: model.healthPhase, isEmpty: model.health == nil,
                        emptyText: "Aucune information.", retry: model.loadHealth)
            if let health = model.health {
                if !health.problems.isEmpty {
                    Section {
                        ForEach(health.problems) { check in
                            NoticeStrip(text: MacStatusView.checkTitle(check.name) + " : "
                                        + (check.detail ?? "État : \(check.status)"))
                                .bareRow()
                        }
                    } header: { SectionLabel("Causes") }
                }
                Section {
                    HStack {
                        Text("Gateway").textRole(.ui).foregroundStyle(Theme.ink)
                        Spacer(minLength: 8)
                        StatusChip(text: health.isHealthy ? "En bonne santé" : "Dégradé",
                                   tone: health.isHealthy ? .ok : .caution,
                                   symbol: health.isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    }
                    .frame(minHeight: Theme.target)
                    .accessibilityElement(children: .combine)
                    .cardRow()
                    if let state = health.gatewayState { InfoRow("État", state).cardRow() }
                    if let version = health.version { InfoRow("Version", version).cardRow() }
                    if let capabilities = model.capabilities {
                        InfoRow("Plateforme", capabilities.platform).cardRow()
                        InfoRow("Modèle exposé", capabilities.model).cardRow()
                    }
                } header: { SectionLabel("Gateway") }
                if !health.platforms.isEmpty {
                    Section {
                        ForEach(health.platforms) { platform in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(platform.name).textRole(.uiStrong).foregroundStyle(Theme.ink)
                                    Spacer(minLength: 8)
                                    StatusChip(text: platform.state, tone: platform.needsAttention ? .caution : .ok,
                                               symbol: platform.needsAttention ? "exclamationmark.triangle" : "circle.fill")
                                }
                                if let message = platform.errorMessage {
                                    Text(message).textRole(.meta).foregroundStyle(Theme.inkSecondary)
                                }
                            }
                            .frame(minHeight: Theme.target)
                            .accessibilityElement(children: .combine)
                            .cardRow()
                        }
                    } header: { SectionLabel("Connexions") }
                }
            }
            if let capabilities = model.capabilities, !capabilities.features.isEmpty {
                Section {
                    ForEach(capabilities.features.keys.sorted(), id: \.self) { key in
                        let available = capabilities.features[key] ?? false
                        HStack {
                            Text(MacStatusView.featureTitle(key)).textRole(.ui).foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            StatusChip(text: available ? "Disponible" : "Absente", tone: available ? .ok : .neutral,
                                       symbol: available ? "checkmark.circle.fill" : "circle")
                        }
                        .frame(minHeight: Theme.target)
                        .accessibilityElement(children: .combine)
                        .cardRow()
                    }
                } header: { SectionLabel("Fonctions disponibles") }
            }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .navigationTitle("État du Mac")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await model.loadHealth() }
        .task { await model.loadHealth() }
    }

    static func checkTitle(_ name: String) -> String {
        switch name {
        case "state_db": "Base d’état"
        case "session_store": "Stockage des sessions"
        case "config": "Configuration"
        case "model": "Modèle"
        case "disk": "Disque"
        case "gateway": "Gateway"
        case "background_queues": "Tâches en arrière-plan"
        default: name
        }
    }

    static func featureTitle(_ key: String) -> String {
        switch key {
        case "run_steer": "Orienter un run en cours"
        case "run_approval_response": "Répondre aux approbations"
        case "approval_events": "Événements d’approbation"
        case "session_resources": "Ressources de session"
        case "run_stop": "Arrêter un run"
        case "run_submission": "Lancer des runs"
        case "run_status": "Statut des runs"
        case "model_options": "Choix du modèle"
        case "session_fork": "Dupliquer une session"
        case "session_model_lock": "Modèle verrouillé par session"
        case "skills_api": "Liste des skills"
        case "reasoning_streaming": "Raisonnement en direct"
        case "jobs_admin": "Gestion des jobs"
        case "admin_config_rw": "Configuration en écriture"
        case "memory_write_api": "Écriture de la mémoire"
        case "runs_idempotency": "Envois sans doublon"
        default: key.replacingOccurrences(of: "_", with: " ")
        }
    }
}
