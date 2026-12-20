import SwiftUI

/// Feuille « Nouveau groupe » : nom, 2 a 6 Bots, sujet de depart facultatif.
struct NewGroupView: View {
    @StateObject private var viewModel: NewGroupViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClose = false
    private let onCreated: (GroupRoom, TopicRetry) -> Void

    init(bots: [Bot], onCreated: @escaping (GroupRoom, TopicRetry) -> Void) {
        _viewModel = StateObject(wrappedValue: NewGroupViewModel(bots: bots))
        self.onCreated = onCreated
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nom du groupe", text: $viewModel.name)
                        .textRole(.ui)
                        .cardRow()
                } header: {
                    SectionLabel("Nom")
                }
                Section {
                    ForEach(viewModel.bots) { bot in
                        Button {
                            viewModel.toggle(bot.profile)
                        } label: {
                            HStack(spacing: 12) {
                                AgentTile(name: bot.name, size: 32)
                                Text(bot.name).textRole(.ui).foregroundStyle(Theme.ink)
                                Spacer(minLength: 8)
                                Image(systemName: viewModel.selected.contains(bot.profile)
                                      ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(viewModel.selected.contains(bot.profile) ? Theme.brandInk : Theme.inkTertiary)
                            }
                            .frame(minHeight: Theme.target)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .cardRow()
                        .accessibilityAddTraits(viewModel.selected.contains(bot.profile) ? .isSelected : [])
                    }
                } header: {
                    HStack {
                        SectionLabel("Participants")
                        if viewModel.isLoadingProfiles { ProgressView().controlSize(.mini) }
                    }
                } footer: {
                    Text(viewModel.profilesUnavailable
                         ? "Choisis de 2 à 6 bots. La liste des profils du Mac est indisponible : ajoute un nom ci-dessous."
                         : "Choisis de 2 à 6 bots.")
                        .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }
                Section {
                    HStack {
                        TextField("Nom du profil (ex. qa)", text: $viewModel.manualName)
                            .textRole(.ui)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { viewModel.addManualMember() }
                        Button("Ajouter") { viewModel.addManualMember() }
                            .textRole(.uiStrong)
                            .foregroundStyle(Theme.brandInk)
                            .frame(minHeight: Theme.target)
                            .disabled(viewModel.manualName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .cardRow()
                } header: {
                    SectionLabel("Ajouter un profil")
                } footer: {
                    if let error = viewModel.manualError { NoticeStrip(text: error, tone: .danger) }
                }
                Section {
                    TextField("Premier message, facultatif", text: $viewModel.topic, axis: .vertical)
                        .textRole(.ui)
                        .lineLimit(1...5)
                        .cardRow()
                } header: {
                    SectionLabel("Sujet de départ")
                }
                if let message = viewModel.errorMessage {
                    Section { NoticeStrip(text: message, tone: .danger).cardRow() }
                }
                Section {
                    Button {
                        Task { await viewModel.create() }
                    } label: {
                        Text("Créer").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primaryAction)
                    .disabled(!viewModel.canCreate)
                    .accessibilityHint(viewModel.createHint)
                    .listRowBackground(Color.clear)
                }
            }
            .stagePage()
            .tint(Theme.brandInk)
            .navigationTitle("Nouveau groupe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { if viewModel.pendingUncertain { confirmingClose = true } else { dismiss() } }.disabled(viewModel.isCreating)
                }
            }
            .task { await viewModel.loadProfiles() }
            .interactiveDismissDisabled(viewModel.isCreating || viewModel.pendingUncertain)
            .confirmationDialog(NewGroupViewModel.closeConfirmationMessage, isPresented: $confirmingClose,
                                titleVisibility: .visible) {
                Button("Fermer quand même", role: .destructive) { viewModel.abandonPending(); dismiss() }
                Button("Rester", role: .cancel) {}
            }
            .onChange(of: viewModel.created) { _, opened in
                guard let opened else { return }
                onCreated(opened.room, opened.retry)
                dismiss()
            }
        }
    }
}
