import SwiftUI

/// Action en attente de confirmation ou de saisie dans la liste des taches.
enum SessionPendingAction: Identifiable, Equatable {
    case rename(UUID)
    case delete(UUID)
    case model(UUID)

    var id: String {
        switch self {
        case let .rename(id): "rename-\(id)"
        case let .delete(id): "delete-\(id)"
        case let .model(id): "model-\(id)"
        }
    }
}

/// Feuille « Modèle… » : liste des modèles du Mac ; le choix verrouille le modèle de la session.
struct SessionModelSheet: View {
    let profile: String?
    let onPick: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ModelOptionsView(profile: profile) { provider, model in
                onPick(provider, model)
                dismiss()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .tint(Theme.brandInk)
        .presentationBackground(Theme.elevated)
    }
}

/// Modele verrouille ou derniere reponse, avec un cadenas (et son libelle) quand il est verrouille :
/// l'etat n'est pas porte par la couleur seule.
struct SessionModelLabel: View {
    let conversation: Conversation

    var body: some View {
        if let model = conversation.displayModel {
            HStack(spacing: 3) {
                if conversation.lockedModel != nil {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .accessibilityLabel("Modèle verrouillé")
                }
                Text(model).font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
            }
        }
    }
}

/// Alertes, confirmation de suppression et feuille de modèle de la liste des tâches.
struct SessionActionPresentation: ViewModifier {
    @ObservedObject var store: ConversationStore
    @Binding var pending: SessionPendingAction?
    @Binding var renameText: String
    @Binding var error: String?
    /// Appelé après une suppression (locale ou sur le Mac), pour que l’écran de chat s’ajuste.
    let onDeleted: (UUID) -> Void

    private var renamingID: UUID? {
        if case let .rename(id) = pending { id } else { nil }
    }
    private var deletingID: UUID? {
        if case let .delete(id) = pending { id } else { nil }
    }
    private var modelID: UUID? {
        if case let .model(id) = pending { id } else { nil }
    }

    func body(content: Content) -> some View {
        content
            .tint(Theme.brandInk)
            .alert("Renommer la tâche", isPresented: Binding(
                get: { renamingID != nil }, set: { if !$0, renamingID != nil { pending = nil } })) {
                TextField("Titre", text: $renameText)
                Button("Annuler", role: .cancel) {}
                Button("Renommer") {
                    guard let id = renamingID else { return }
                    let title = renameText
                    Task { error = await SessionActions.rename(id: id, to: title, store: store) }
                }
            } message: {
                if let id = renamingID, store.conversation(id: id)?.sessionID != nil {
                    Text("Le nouveau titre est aussi enregistré sur le Mac.")
                }
            }
            .confirmationDialog(
                deletingID.flatMap { store.conversation(id: $0)?.title } ?? "Supprimer la tâche ?",
                isPresented: Binding(
                    get: { deletingID != nil }, set: { if !$0, deletingID != nil { pending = nil } }),
                titleVisibility: .visible
            ) {
                if let id = deletingID, let conversation = store.conversation(id: id) {
                    Button("Supprimer sur cet iPhone seulement", role: .destructive) {
                        store.delete(ids: [id])
                        onDeleted(id)
                    }
                    if conversation.sessionID != nil, !conversation.isBotChat {
                        Button("Supprimer aussi sur le Mac", role: .destructive) {
                            Task {
                                error = await SessionActions.deleteOnMac(id: id, store: store)
                                if store.conversation(id: id) == nil { onDeleted(id) }
                            }
                        }
                    }
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                if let id = deletingID, let conversation = store.conversation(id: id) {
                    if conversation.sessionID != nil, !conversation.isBotChat {
                        Text("Sur cet iPhone seulement : la conversation reste sur le Mac. Sur le Mac aussi : elle y est effacée, sans retour possible.")
                    } else {
                        Text("Cette action est définitive.")
                    }
                }
            }
            .sheet(isPresented: Binding(
                get: { modelID != nil }, set: { if !$0, modelID != nil { pending = nil } })) {
                if let id = modelID, let conversation = store.conversation(id: id) {
                    SessionModelSheet(profile: conversation.profile) { provider, model in
                        Task { error = await SessionActions.lockModel(id: id, provider: provider, model: model, store: store) }
                    }
                }
            }
            .alert("Action impossible", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
    }
}
