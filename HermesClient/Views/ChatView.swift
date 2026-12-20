import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @ObservedObject var store: ConversationStore
    @ObservedObject var viewModel: ChatViewModel
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var availableModels: [String] = []
    @AppStorage(AppSettings.modelKey) private var model = AppSettings.defaultModel
    @AppStorage(AppSettings.modelProviderKey) private var modelProvider = ""
    @State private var showCatalog = false
    @AppStorage(AppSettings.baseURLKey) private var baseURL = ""
    @FocusState private var inputFocused: Bool
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showsPhotoPicker = false
    @State private var showsFileImporter = false
    @State private var exportURL: URL?
    @State private var exportFailed = false
    @Environment(\.scenePhase) private var scenePhase
    /// Regular (iPad plein ecran, split view large) : liste des taches en colonne permanente.
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Le fil depasse la hauteur visible : seul cas ou l'on suit le dernier message.
    @State private var contentOverflows = false
    @State private var columns: NavigationSplitViewVisibility = .doubleColumn

    init(store: ConversationStore, viewModel: ChatViewModel) {
        self.store = store
        self.viewModel = viewModel
    }

    /// Le cote gauche (rail + conversations) appartient a la coquille (`RootView`).
    private var showsSidebar: Bool { false }

    var body: some View {
        if showsSidebar {
            NavigationSplitView(columnVisibility: $columns) {
                ConversationListView(
                    store: store,
                    currentID: viewModel.conversationID,
                    onSelect: viewModel.open,
                    onDelete: viewModel.conversationsDeleted,
                    onNew: { viewModel.newConversation(in: $0) },
                    onProjectDeleted: viewModel.projectDeleted,
                    embedded: true
                )
            } detail: {
                main
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            main
        }
    }

    private var main: some View {
        NavigationStack {
            Group {
                if isConfigured {
                    sheet
                } else {
                    WelcomeView()
                }
            }
            .task(id: baseURL) {
                await SessionSync.refresh(store: store)
                viewModel.refreshTranscriptIfNeeded()
                await loadModels()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background:
                    viewModel.enterBackground()
                    RunMonitor.scheduleRefresh(store: store)
                case .active:
                    viewModel.resume()
                    Task {
                        await RunMonitor.refresh(store: store, skipping: viewModel.followedMessageID)
                        // Conversations ouvertes ou poursuivies sur le Mac pendant l'absence.
                        await SessionSync.refresh(store: store, minimumInterval: 15)
                        viewModel.refreshTranscriptIfNeeded()
                    }
                default:
                    viewModel.saveProgress()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: RunNotifier.openTask)) { note in
                if let id = note.object as? UUID, let conversation = store.conversation(id: id) {
                    showHistory = false
                    viewModel.open(conversation)
                }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                Task { await loadModels() }
            }) {
                SettingsView()
            }
            .sheet(isPresented: $showCatalog) {
                NavigationStack {
                    ModelOptionsView(profile: viewModel.profile,
                                     selected: (modelProvider.isEmpty ? nil : modelProvider, model)) { provider, name in
                        model = name
                        modelProvider = provider
                        showCatalog = false
                    }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { showCatalog = false } } }
                }
            }
            .sheet(isPresented: $showHistory) {
                ConversationListView(
                    store: store,
                    currentID: viewModel.conversationID,
                    onSelect: viewModel.open,
                    onDelete: viewModel.conversationsDeleted,
                    onNew: { viewModel.newConversation(in: $0) },
                    onProjectDeleted: viewModel.projectDeleted
                )
            }
        }
    }

    private var isConfigured: Bool { HermesAPIClient.normalizedBaseURL(baseURL) != nil }

    @AppStorage(AppSettings.botsKey) private var botsData: Data?
    private var bots: [Bot] { Bot.decode(botsData) }

    /// Bot de la tache : choisissable tant qu'elle n'a pas commence, affiche ensuite.
    @ViewBuilder
    private var botLine: some View {
        let label = Bot.label(for: viewModel.profile, in: bots)
        if !bots.isEmpty, viewModel.messages.isEmpty, viewModel.source == nil {
            Menu {
                Picker("Bot", selection: Binding(get: { viewModel.profile }, set: { viewModel.setBot($0) })) {
                    Text(Bot.principalName).tag(String?.none)
                    ForEach(bots) { bot in
                        Text(bot.name).tag(String?.some(bot.profile))
                    }
                }
            } label: {
                Label("Bot · \(label)", systemImage: "person.crop.circle")
                    .textRole(.metaStrong)
            }
            .tint(Theme.inkSecondary)
            .accessibilityLabel("Bot : \(label)")
        } else if viewModel.profile != nil {
            Label("Bot · \(label)", systemImage: "person.crop.circle")
                .textRole(.meta)
                .foregroundStyle(Theme.inkSecondary)
        }
    }

    // MARK: - Fiche

    private var sheet: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        botLine
                        if !store.projects.isEmpty, viewModel.profile == nil { projectMenu }
                        if let source = viewModel.source {
                            Label("Conversation du Mac · \(source)", systemImage: "desktopcomputer")
                                .textRole(.meta)
                                .foregroundStyle(Theme.inkSecondary)
                        }
                        if !viewModel.messages.isEmpty {
                            SheetHeader(state: lastAnswer?.state, startedAt: lastAnswer?.startedAt,
                                        seconds: lastAnswer?.seconds, number: viewModel.taskNumber)
                        }
                    }
                    if viewModel.messages.isEmpty {
                        if viewModel.isLoadingTranscript {
                            ProgressView("Chargement depuis le Mac…")
                                .textRole(.ui)
                                .frame(maxWidth: .infinity)
                        } else if let error = viewModel.transcriptError {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(error)
                                    .textRole(.ui)
                                    .foregroundStyle(Theme.danger)
                                Button("Réessayer", systemImage: "arrow.clockwise") {
                                    viewModel.refreshTranscriptIfNeeded()
                                }
                                .buttonStyle(.secondaryAction)
                            }
                        } else if viewModel.source == nil {
                            VStack(spacing: 10) {
                                Text("Hermes").textRole(.wordmark).foregroundStyle(Theme.ink)
                                Text("Décris la tâche. L’agent la traite sur le Mac, et le résultat s’affiche ici.")
                                    .textRole(.ui)
                                    .foregroundStyle(Theme.inkSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 64)
                        }
                    }
                    ForEach(viewModel.messages) { message in
                        Group {
                            if message.role == .user {
                                PromptPlate(text: message.text, attachments: message.attachments ?? [])
                            } else {
                                VStack(alignment: .leading, spacing: 20) {
                                    AnswerView(message: message, onRetry: retryAction(for: message))
                                    RunControlSection(
                                        message: message,
                                        isBusy: viewModel.controlBusy.contains(message.id),
                                        errorText: viewModel.controlErrors[message.id],
                                        onChoice: { viewModel.respondToApproval(messageID: message.id, choice: $0) },
                                        onAnswer: { viewModel.answerClarification(messageID: message.id, answer: $0) })
                                }
                            }
                        }
                        .id(message.id)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                }
                .padding(.horizontal, Theme.margin)
                .padding(.top, 8)
                .padding(.bottom, 16)
                // iPad : colonne de lecture centree plutot qu'une ligne de 1000 pt.
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height > geometry.containerSize.height
                    - geometry.contentInsets.top - geometry.contentInsets.bottom
            } action: { _, overflows in
                contentOverflows = overflows
            }
            .background(Theme.stage.ignoresSafeArea())
            .scrollEdgeEffectStyle(.soft, for: .all)
            .onChange(of: viewModel.messages) { _, _ in
                // Un fil plus court que l'ecran reste cale en haut : y defiler « vers le bas »
                // le decollerait de la bande (vide au-dessus du premier message).
                Task { @MainActor in
                    await Task.yield()
                    if contentOverflows { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                }
            }
        }
        .safeAreaBar(edge: .bottom) { composer }
        .sheet(isPresented: Binding(get: { exportURL != nil }, set: { shown in
            guard !shown else { return }
            // L'export ne reste pas dans tmp une fois l'apercu ferme.
            if let exportURL { ConversationExport.remove(exportURL) }
            exportURL = nil
        })) {
            if let exportURL { QuickLookPreview(url: exportURL).ignoresSafeArea() }
        }
        .alert("Export impossible", isPresented: $exportFailed) { Button("OK", role: .cancel) {} }
        .navigationBarTitleDisplayMode(.inline)
        .tint(Theme.brandInk)
        .toolbar {
            if !showsSidebar {
                ToolbarItem(placement: .topBarLeading) { ShellMenuButton() }
            }
            ToolbarItem(placement: .principal) {
                modelMenu
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Exporter en Markdown", systemImage: "square.and.arrow.up") { exportConversation() }
                    .disabled(viewModel.messages.isEmpty || viewModel.isSending)
                Button("Réglages", systemImage: "gearshape") { showSettings = true }
                Button("Nouvelle tâche", systemImage: "square.and.pencil") {
                    viewModel.newConversation()
                    inputFocused = true
                }
                .disabled(viewModel.messages.isEmpty)
            }
        }
    }

    /// Ecrit le fil en Markdown et l'ouvre dans QuickLook (partage, enregistrement dans Fichiers).
    private func exportConversation() {
        let title = store.conversation(id: viewModel.conversationID)?.title ?? Conversation.untitled
        do {
            exportURL = try ConversationExport.write(title: title, messages: viewModel.messages)
        } catch {
            exportFailed = true
        }
    }

    private var lastAnswer: ChatMessage? {
        viewModel.messages.last { $0.role == .assistant }
    }

    private func retryAction(for message: ChatMessage) -> (() -> Void)? {
        guard viewModel.canRetry, message.id == viewModel.messages.last?.id else { return nil }
        return { viewModel.retry() }
    }

    /// Projet de la tache, et menu pour la ranger ailleurs.
    private var projectMenu: some View {
        Menu {
            ProjectPicker(projects: store.projects, selection: viewModel.projectID, onSelect: viewModel.setProject)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: viewModel.project == nil ? "tray" : "folder")
                Text(viewModel.project?.name ?? "Sans projet")
                    .textRole(.uiStrong)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .foregroundStyle(viewModel.project == nil ? Theme.inkSecondary : Theme.brandInk)
        }
        .accessibilityLabel("Projet : \(viewModel.project?.name ?? "aucun")")
    }

    /// Plaque du modele : choix du modele pour les prochaines demandes.
    private var modelMenu: some View {
        Menu {
            Button("Catalogue du Mac…", systemImage: "list.bullet") { showCatalog = true }
            Picker("Raccourcis", selection: shortcutSelection) {
                ForEach(menuModels, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            if availableModels.isEmpty {
                Button("Charger depuis les réglages…") { showSettings = true }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model)
                    .textRole(.uiStrong)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, 6)
        }
        .tint(Theme.ink)
        .accessibilityLabel("Modèle : \(model)")
    }

    /// Raccourci `model_routes` : le choisir efface le fournisseur (repli, le Mac resout seul).
    private var shortcutSelection: Binding<String> {
        Binding(get: { modelProvider.isEmpty ? model : "" },
                set: { model = $0; modelProvider = "" })
    }

    /// Le modele courant reste choisissable meme s'il n'est pas (ou plus) liste par le serveur.
    private var menuModels: [String] {
        availableModels.contains(model) ? availableModels : [model] + availableModels
    }

    private func loadModels() async {
        guard let configuration = try? AppSettings.configuration(),
              let models = try? await HermesAPIClient().listModels(configuration: configuration)
        else { return }
        availableModels = models
    }

    // MARK: - Saisie

    private var composer: some View {
        let canSteerNow = viewModel.canSteer && !viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            if !viewModel.attachments.isEmpty || viewModel.attachmentError != nil { attachmentTray }
            if viewModel.canSteer {
                Text("Consigne").textRole(.metaStrong).foregroundStyle(Theme.inkSecondary)
                    .padding(.leading, 16)
            }
            HStack(alignment: .bottom, spacing: 2) {
                Menu {
                    Button("Photo", systemImage: "photo") { showsPhotoPicker = true }
                    Button("Fichier texte", systemImage: "doc") { showsFileImporter = true }
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.chrome)
                .disabled(viewModel.isSending)
                .accessibilityLabel("Joindre")

                TextField("", text: $viewModel.draft,
                          prompt: Text(viewModel.canSteer ? "Guide l’agent pendant qu’il travaille" : "Nouvelle demande")
                              .foregroundStyle(Theme.inkTertiary),
                          axis: .vertical)
                    .accessibilityLabel(viewModel.canSteer ? "Consigne" : "Nouvelle demande")
                    .textRole(.body)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .padding(.vertical, 11)

                if canSteerNow {
                    Button { viewModel.sendSteer() } label: {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.brandInk)
                            .frame(width: 36, height: 36)
                            .background(Theme.layer(8), in: .circle)
                            .frame(width: Theme.target, height: Theme.target)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Envoyer la consigne")
                }

                Button {
                    if viewModel.isSending { viewModel.stop() } else { viewModel.send() }
                } label: {
                    let enabled = viewModel.isSending || viewModel.canSend
                    Image(systemName: viewModel.isSending ? "stop.fill" : "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(enabled ? Theme.onBrand : Theme.inkTertiary)
                        .frame(width: 36, height: 36)
                        .background(enabled ? Theme.brand : Theme.layer(10), in: .circle)
                        .frame(width: Theme.target, height: Theme.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.isSending && !viewModel.canSend)
                .accessibilityLabel(viewModel.isSending ? "Arrêter" : "Envoyer")
                .sensoryFeedback(.impact, trigger: viewModel.isSending)
            }
            .padding(.horizontal, 4)
            .background(Theme.elevated, in: .rect(cornerRadius: Theme.Radius.composer))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.composer).stroke(Theme.stroke, lineWidth: 1)
            }
            if let steerError = viewModel.steerError {
                Text(steerError).textRole(.meta).foregroundStyle(Theme.danger).padding(.leading, 16)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickedPhotos, maxSelectionCount: 4, matching: .images)
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) { await viewModel.addImageAsync(data) }
                    else { viewModel.attachmentError = AttachmentError.unreadableImage.errorDescription }
                }
            }
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            // Taille verifiee avant lecture, lecture hors du thread principal.
            Task {
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try await AttachmentPreparer.readFile(at: url)
                        viewModel.addFile(data, filename: url.lastPathComponent,
                                          mimeType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType)
                    } catch AttachmentError.tooLarge {
                        viewModel.attachmentError = "Fichier trop volumineux : \(url.lastPathComponent) (\(AttachmentPreparer.maxTextFileBytes / 1024) Ko maximum)."
                    } catch {
                        viewModel.attachmentError = "Fichier illisible : \(url.lastPathComponent)."
                    }
                }
            }
        }
    }

    private var attachmentTray: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.attachments) { attachment in
                        HStack(spacing: 6) {
                            Image(systemName: attachment.kind == .image ? "photo" : "doc")
                            Text(attachment.filename).lineLimit(1)
                            Button { viewModel.removeAttachment(attachment.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .accessibilityLabel("Retirer \(attachment.filename)")
                        }
                        .textRole(.meta)
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.layer(7), in: .capsule)
                    }
                }
            }
            if let error = viewModel.attachmentError {
                Text(error).textRole(.meta).foregroundStyle(Theme.danger)
            }
        }
    }

    private static let bottomID = "bottom"
}

#Preview {
    let store = ConversationStore(fileURL: nil)
    ChatView(store: store, viewModel: ChatViewModel(store: store))
}
