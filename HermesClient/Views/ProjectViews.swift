import SwiftUI

/// Creation ou modification d'un projet.
struct ProjectEditor: View {
    @ObservedObject var store: ConversationStore
    @State private var project: Project
    private let isNew: Bool
    var onDelete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    init(store: ConversationStore, project: Project? = nil, onDelete: (() -> Void)? = nil) {
        self.store = store
        _project = State(initialValue: project ?? Project(name: ""))
        isNew = project == nil
        self.onDelete = onDelete
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Ex. Mon application", text: $project.name)
                        .textRole(.body)
                        .foregroundStyle(Theme.ink)
                        .cardRow()
                } header: {
                    SectionLabel("Nom")
                }
                Section {
                    TextField("/Users/…/Documents/MonProjet", text: Binding(
                        get: { project.path ?? "" },
                        set: { project.path = $0 }
                    ), axis: .vertical)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .cardRow()
                } header: {
                    SectionLabel("Dossier sur le Mac")
                } footer: {
                    Text("Facultatif. L’agent travaille dans ce dossier pour les tâches du projet.")
                        .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }
                if !isNew {
                    Section {
                        Button("Supprimer le projet", role: .destructive) { confirmDelete = true }
                            .textRole(.uiStrong)
                            .foregroundStyle(Theme.danger)
                            .cardRow()
                    } footer: {
                        Text("Ses tâches sont conservées, sans projet.")
                            .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.elevated.ignoresSafeArea())
            .navigationTitle(isNew ? "Nouveau projet" : "Projet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer", systemImage: "checkmark") {
                        if project.name.trimmingCharacters(in: .whitespaces).isEmpty, let folder = project.folder {
                            project.name = Project.suggestedName(for: folder)
                        }
                        store.save(project)
                        dismiss()
                    }
                    .disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty && project.folder == nil)
                }
            }
            .confirmationDialog("Supprimer « \(project.name) » ?", isPresented: $confirmDelete,
                                titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    store.deleteProject(id: project.id)
                    onDelete?()
                    dismiss()
                }
            }
        }
        .tint(Theme.brandInk)
        .presentationBackground(Theme.elevated)
    }
}

/// Ligne de projet : nom, dossier, nombre de taches.
struct ProjectRow: View {
    let project: Project
    let count: Int
    @ScaledMetric(relativeTo: .subheadline) private var markWidth = 22.0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: markWidth, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).textRole(.ui).foregroundStyle(Theme.ink).lineLimit(2)
                if let folder = project.folder {
                    Text(folder)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.inkTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Text("\(count)")
                .textRole(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.inkTertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(minHeight: Theme.target, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(project.name), \(NavText.count(count, "tâche", "tâches"))")
    }
}

/// Menu de rangement : choisir le projet d'une tache.
struct ProjectPicker: View {
    let projects: [Project]
    let selection: UUID?
    let onSelect: (UUID?) -> Void

    var body: some View {
        Picker("Projet", selection: Binding(get: { selection }, set: onSelect)) {
            Label("Sans projet", systemImage: "tray").tag(UUID?.none)
            ForEach(projects) { project in
                Label(project.name, systemImage: "folder").tag(Optional(project.id))
            }
        }
    }
}
