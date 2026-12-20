import SwiftUI

/// Fiche d'une tache kanban en lecture seule : etat, resume, liens et commentaires (ADR-0001 : aucune ecriture en v1).
struct KanbanDetailView: View {
    let card: KanbanCard
    let model: ManagementViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var detail: KanbanTaskDetail?
    @State private var phase: Phase = .loading

    private enum Phase { case loading, loaded, unavailable, failed(String) }

    var body: some View {
        NavigationStack {
            List {
                let current = detail?.card ?? card
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(current.title).textRole(.sectionTitle).foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        StatusChip(text: NavText.statusTitle(current.status))
                    }
                    .bareRow()
                }
                Section {
                    InfoRow("Repère", card.id, mono: true).cardRow()
                    InfoRow("État", NavText.statusTitle(current.status)).cardRow()
                    if let assignee = current.assignee {
                        HStack(spacing: 10) {
                            Text("Assignée à").textRole(.ui).foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            AgentTile(name: assignee, size: 24)
                            Text("@\(assignee)").textRole(.ui).foregroundStyle(Theme.inkSecondary)
                        }
                        .frame(minHeight: Theme.target)
                        .accessibilityElement(children: .combine)
                        .cardRow()
                    }
                    if current.priority != 0 { InfoRow("Priorité", "\(current.priority)").cardRow() }
                }
                if let detail {
                    if let body = detail.body {
                        Section {
                            Text(body).textRole(.body).foregroundStyle(Theme.ink).textSelection(.enabled).cardRow()
                        } header: { SectionLabel("Description") }
                    }
                    if let summary = detail.summary {
                        Section {
                            Text(summary).textRole(.body).foregroundStyle(Theme.ink).textSelection(.enabled).cardRow()
                        } header: { SectionLabel("Dernier résumé") }
                    }
                    if !detail.parents.isEmpty || !detail.children.isEmpty {
                        Section {
                            if !detail.parents.isEmpty { InfoRow("Parents", detail.parents.joined(separator: ", "), mono: true).cardRow() }
                            if !detail.children.isEmpty { InfoRow("Enfants", detail.children.joined(separator: ", "), mono: true).cardRow() }
                        } header: { SectionLabel("Liens") }
                    }
                    Section {
                        if detail.comments.isEmpty {
                            Text("Aucun commentaire").textRole(.ui).foregroundStyle(Theme.inkSecondary).cardRow()
                        }
                        ForEach(detail.comments) { comment in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(comment.author.isEmpty ? "—" : "@\(comment.author)").textRole(.metaStrong)
                                        .foregroundStyle(Theme.ink)
                                    Spacer()
                                    if let date = comment.createdAt {
                                        Text(date.formatted(date: .abbreviated, time: .shortened)).textRole(.caption)
                                            .monospacedDigit().foregroundStyle(Theme.inkTertiary)
                                    }
                                }
                                Text(comment.body).textRole(.ui).foregroundStyle(Theme.ink).textSelection(.enabled)
                            }
                            .padding(.vertical, 4)
                            .cardRow()
                        }
                    } header: { SectionLabel("Commentaires (\(detail.comments.count))") }
                } else {
                    switch phase {
                    case .loading: Section { InlineLoading(text: "Chargement…").bareRow() }
                    case .unavailable:
                        Section {
                            Text("Détail indisponible sur ce serveur.").textRole(.ui).foregroundStyle(Theme.inkSecondary).bareRow()
                        }
                    case let .failed(message): Section { NoticeStrip(text: message, tone: .danger).bareRow() }
                    case .loaded: EmptyView()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .stagePage()
            .navigationTitle("Tâche")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { dismiss() } } }
            .task {
                switch await model.detail(of: card) {
                case let .success(value?): detail = value; phase = .loaded
                case .success(nil): phase = .unavailable
                case let .failure(error): phase = .failed(error.localizedDescription)
                }
            }
        }
        .tint(Theme.brandInk)
        .presentationDetents([.medium, .large])
    }
}
