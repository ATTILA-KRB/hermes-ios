import SwiftUI

/// Gestion du Mac en lecture seule : kanban, skills et bots (proxy :8443, ADR-0001).
struct ManagementView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case kanban = "Kanban", skills = "Skills", bots = "Bots"
        var id: String { rawValue }
    }

    /// Poussé dans une pile existante (onglet Plus) : ni pile propre ni bouton « Fermer ».
    var embedded = false

    @Environment(\.dismiss) private var dismiss
    @State private var model = ManagementViewModel()
    @State private var tab: Tab = .kanban
    @State private var selected: KanbanCard?

    var body: some View {
        if embedded {
            screen
        } else {
            NavigationStack { screen }
        }
    }

    private var screen: some View {
        VStack(spacing: 0) {
            PageTabs(tabs: Tab.allCases.map { (value: $0, title: $0.rawValue) }, selection: $tab)
            content
        }
        .background(Theme.stage.ignoresSafeArea())
        .navigationTitle("Gestion")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .sheet(item: $selected) { card in KanbanDetailView(card: card, model: model) }
        .task { await model.load() }
        .refreshable { await model.load() }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            ProgressView().frame(maxHeight: .infinity)
        case .loading where model.cards.isEmpty && model.skills.isEmpty && model.profiles.isEmpty:
            ProgressView().frame(maxHeight: .infinity)
        case .unavailable:
            EmptyState(symbol: "lock.slash", title: "Gestion indisponible",
                       message: "Renseigne le jeton de gestion dans les Réglages et vérifie que le proxy tourne sur le Mac.")
                .frame(maxHeight: .infinity)
        case .unauthorized:
            EmptyState(symbol: "key.slash", title: "Jeton refusé",
                       message: "Le jeton a été révoqué ou a expiré. Génère-en un nouveau sur le Mac.")
                .frame(maxHeight: .infinity)
        case let .failed(message):
            EmptyState(symbol: "wifi.slash", title: "Mac injoignable", message: message)
                .frame(maxHeight: .infinity)
        default:
            list
        }
    }

    private static func statusTone(_ status: String) -> Tone {
        switch status.lowercased() {
        case "done", "completed", "complete": .ok
        case "blocked", "failed", "error": .danger
        case "running", "in_progress", "doing", "active": .brand
        default: .neutral
        }
    }

    private var list: some View {
        List {
            switch tab {
            case .kanban:
                if model.cardSections.isEmpty {
                    EmptyState(symbol: "rectangle.3.group",
                               title: "Aucune carte sur le kanban",
                               message: "Les tâches créées sur le Mac apparaîtront ici.")
                        .bareRow()
                }
                ForEach(model.cardSections, id: \.status) { section in
                    Section {
                        ForEach(section.cards) { card in
                            Button { selected = card } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(card.title).textRole(.uiStrong).foregroundStyle(Theme.ink)
                                        .multilineTextAlignment(.leading)
                                    HStack(spacing: 8) {
                                        if let assignee = card.assignee {
                                            AgentTile(name: assignee, size: 20)
                                            Text("@\(assignee)").textRole(.meta).foregroundStyle(Theme.inkSecondary)
                                        }
                                        Text(card.id).font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(Theme.inkTertiary)
                                        Spacer(minLength: 4)
                                        StatusChip(text: NavText.statusTitle(card.status), tone: Self.statusTone(card.status))
                                    }
                                }
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, minHeight: Theme.target, alignment: .leading)
                                .contentShape(.rect)
                                .accessibilityElement(children: .combine)
                            }
                            .buttonStyle(.plain)
                            .cardRow()
                        }
                    } header: {
                        HStack(spacing: 8) {
                            SectionLabel(NavText.statusTitle(section.status))
                            Text("\(section.cards.count)").textRole(.caption).monospacedDigit()
                                .foregroundStyle(Theme.inkTertiary)
                        }
                        .textCase(nil)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
            case .skills:
                if model.skills.isEmpty {
                    EmptyState(symbol: "sparkles", title: "Aucune skill sur le Mac",
                               message: "Installe-en une depuis le Mac pour la voir ici.")
                        .bareRow()
                }
                Section {
                    ForEach(model.skills) { skill in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.name).textRole(.uiStrong).foregroundStyle(Theme.ink)
                            if !skill.summary.isEmpty {
                                Text(skill.summary).textRole(.meta).foregroundStyle(Theme.inkSecondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, minHeight: Theme.target, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .cardRow()
                    }
                }
            case .bots:
                if model.profiles.isEmpty {
                    EmptyState(symbol: "person.crop.square", title: "Aucun bot sur le Mac",
                               message: "Crée un profil Hermes sur le Mac pour le voir ici.")
                        .bareRow()
                }
                Section {
                    ForEach(model.profiles) { profile in
                        NavigationLink(value: profile) { botRow(profile) }.cardRow()
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .navigationDestination(for: MgmtProfile.self) { profile in botDetail(profile) }
    }

    private func botRow(_ profile: MgmtProfile) -> some View {
        let gateway = NavText.gateway(profile.gatewayRunning)
        return HStack(spacing: 12) {
            AgentTile(name: profile.displayName, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(profile.displayName).textRole(.uiStrong).foregroundStyle(Theme.ink)
                    if profile.name == model.activeProfile {
                        Text("actif").textRole(.caption).foregroundStyle(Theme.brandInk)
                    }
                }
                Text(([profile.name, profile.model].compactMap { $0 }).joined(separator: " · "))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.inkSecondary)
                StatusChip(text: "gateway : " + gateway.label.lowercased(),
                           tone: profile.gatewayRunning == true ? .ok : .neutral, symbol: gateway.symbol)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .frame(minHeight: Theme.target, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Détail = élément de `GET /api/profiles` (pas de route par nom) + sessions récentes du bot.
    private func botDetail(_ profile: MgmtProfile) -> some View {
        List {
            Section {
                InfoRow("Profil", profile.name).cardRow()
                if let value = profile.model { InfoRow("Modèle", value, mono: true).cardRow() }
                if let value = profile.provider { InfoRow("Fournisseur", value).cardRow() }
                if let value = profile.skillCount { InfoRow("Skills", String(value)).cardRow() }
                if let running = profile.gatewayRunning {
                    let gateway = NavText.gateway(running)
                    HStack {
                        Text("Gateway").textRole(.ui).foregroundStyle(Theme.ink)
                        Spacer(minLength: 8)
                        StatusChip(text: gateway.label, tone: running ? .ok : .neutral, symbol: gateway.symbol)
                    }
                    .frame(minHeight: Theme.target)
                    .accessibilityElement(children: .combine)
                    .cardRow()
                }
                if let cost = model.sidebar?.costByProfile[profile.name] {
                    InfoRow("Coût estimé", cost.formatted(.currency(code: "USD"))).cardRow()
                }
            }
            if let summary = profile.summary {
                Section {
                    Text(summary).textRole(.body).foregroundStyle(Theme.ink).cardRow()
                } header: { SectionLabel("Description") }
            }
            let sessions = model.recentSessions(of: profile.name)
            if !sessions.isEmpty {
                Section {
                    ForEach(sessions) { session in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.title ?? "Sans titre").textRole(.ui).foregroundStyle(Theme.ink)
                            Text(NavText.count(session.messageCount, "message", "messages")).textRole(.meta).monospacedDigit()
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: Theme.target, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .cardRow()
                    }
                } header: { SectionLabel("Sessions récentes") }
            }
        }
        .listStyle(.insetGrouped)
        .stagePage()
        .navigationTitle(profile.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }
}
