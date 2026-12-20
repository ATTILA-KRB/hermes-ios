import SwiftUI

/// Liste des taches et des projets : rechercher, rouvrir, ranger, supprimer.
struct ConversationListView: View {
    @ObservedObject var store: ConversationStore
    let currentID: UUID
    let onSelect: (Conversation) -> Void
    let onDelete: (Set<UUID>) -> Void
    /// Nouvelle tache, dans un projet ou non.
    let onNew: (UUID?) -> Void
    var onProjectDeleted: (UUID) -> Void = { _ in }
    /// Colonne laterale permanente (iPad) : pas de bouton Fermer.
    var embedded = false

    @State private var query = ""
    /// Resultat de la recherche (calculee hors du thread principal) ; nil = pas de recherche.
    @State private var searchHits: Set<UUID>?
    @State private var pendingAction: SessionPendingAction?
    @State private var renameText = ""
    @State private var actionError: String?
    @State private var busyIDs: Set<UUID> = []
    @ScaledMetric(relativeTo: .subheadline) private var markWidth = 22
    @ObservedObject private var groups = GroupDirectory.shared
    @AppStorage(AppSettings.botFilterKey) private var filterStorage = ""
    @AppStorage(AppSettings.botsKey) private var botsData: Data?

    private var bots: [Bot] { Bot.decode(botsData) }
    /// Filtre courant ; un bot retire des reglages revient a « Tous ».
    private var filter: BotFilter {
        let filter = BotFilter(storage: filterStorage)
        if case let .bot(profile) = filter, !bots.contains(where: { $0.profile == profile }) { return .all }
        return filter
    }
    private var visibleConversations: [Conversation] { store.conversations(matching: filter) }
    /// Projets : dossiers du bot principal seulement.
    private var showsProjects: Bool { filter == .all || filter == .principal }
    @State private var editing: EditTarget?
    @State private var showsManagement = false
    @State private var showsNewGroup = false
    @State private var openedGroup: OpenedGroup?
    @Environment(\.dismiss) private var dismiss

    /// Feuille : se ferme apres un choix ; colonne permanente (iPad) : reste ouverte.
    private func close() { if !embedded { dismiss() } }

    private enum EditTarget: Identifiable {
        case new
        case existing(Project)
        var id: String {
            switch self {
            case .new: "new"
            case let .existing(project): project.id.uuidString
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                panelHeader
                list
            }
            .background(Theme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { id in
                projectDetail(id)
            }
            .navigationDestination(for: GroupRoom.self) { room in
                GroupChatView(room: room)
            }
            .navigationDestination(item: $openedGroup) { GroupChatView(room: $0.room, topicRetry: $0.retry) }
            .sheet(isPresented: $showsManagement) { ManagementView() }
            .sheet(isPresented: $showsNewGroup) {
                NewGroupView(bots: bots) { openedGroup = OpenedGroup(room: $0, retry: $1) }
            }
            .sheet(item: $editing) { target in
                switch target {
                case .new:
                    ProjectEditor(store: store)
                case let .existing(project):
                    ProjectEditor(store: store, project: project) { onProjectDeleted(project.id) }
                }
            }
        }
        .tint(Theme.brandInk)
    }

    private var list: some View {
        List {
            if query.isEmpty, showsProjects {
                projectsSection
            }
            if query.isEmpty {
                pinnedSection
                groupsSection
            }
            taskSections(visibleConversations.filter { !$0.isBotChat || !query.isEmpty })
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        // Conversations du Mac : a l'ouverture de la liste et en tirant vers le bas.
        .refreshable {
            async let groupsLoaded: Void = groups.load()
            await SessionSync.refresh(store: store)
            await groupsLoaded
        }
        .task {
            async let groupsLoaded: Void = groups.load(minimumInterval: 10)
            await SessionSync.refresh(store: store, minimumInterval: 10)
            await groupsLoaded
        }
        .task(id: SearchKey(query: query, count: store.conversations.count,
                            latest: store.conversations.first?.updatedAt)) {
            await runSearch()
        }
        .modifier(SessionActionPresentation(
            store: store, pending: $pendingAction, renameText: $renameText, error: $actionError,
            onDeleted: { onDelete([$0]) }))
        .overlay {
            if visibleConversations.isEmpty, !showsProjects || store.projects.isEmpty,
               groups.rooms(matching: filter).isEmpty {
                EmptyState(
                    symbol: "tray",
                    title: "Aucune tâche",
                    message: "Les tâches confiées à l’agent, ici ou sur le Mac, apparaîtront ici.")
            } else if !query.isEmpty, let hits = searchHits, !visibleConversations.contains(where: { hits.contains($0.id) }) {
                EmptyState(symbol: "magnifyingglass", title: "Aucun résultat",
                           message: "Aucune tâche ne correspond à « \(query) ».")
            }
        }
    }

    // MARK: - En-tete du panneau

    private var hasMoreActions: Bool {
        AppSettings.managementConfiguration() != nil || !bots.isEmpty || showsProjects
    }

    private var panelHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                if bots.isEmpty {
                    Text("Hermes")
                        .textRole(.wordmark)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    botMenu
                }
                Spacer(minLength: 0)
                if hasMoreActions { moreMenu }
                if !embedded {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.chrome)
                        .accessibilityLabel("Fermer")
                }
            }
            Button {
                onNew(nil)
                close()
            } label: {
                Label("Nouvelle tâche", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.secondaryAction)
            SearchField(text: $query, prompt: "Rechercher une tâche")
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    /// Les actions secondaires tiennent dans un seul menu : la colonne est etroite.
    private var moreMenu: some View {
        Menu {
            if AppSettings.managementConfiguration() != nil {
                Button("Gestion", systemImage: "checklist") { showsManagement = true }
            }
            if !bots.isEmpty {
                Button("Nouveau groupe", systemImage: "person.3.sequence") { showsNewGroup = true }
            }
            if showsProjects {
                Button("Nouveau projet", systemImage: "folder.badge.plus") { editing = .new }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.ink)
                .frame(width: Theme.target, height: Theme.target)
                .contentShape(.rect)
        }
        .accessibilityLabel("Plus d’actions")
    }

    /// Ligne du panneau : fond transparent, sans separateur, rayon de selection a 8 pt du bord.
    private func panelRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
    }

    private func sectionHeader(_ text: String) -> some View {
        SectionLabel(text)
            .padding(.leading, 8)
            .padding(.top, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
    }

    @ViewBuilder
    private var groupsSection: some View {
        let rooms = groups.rooms(matching: filter)
        if !rooms.isEmpty {
            Section {
                ForEach(rooms) { room in
                    panelRow {
                        NavigationLink(value: room) {
                            PanelGroupRow(room: room, hostLabel: filter == .all && room.host != nil
                                          ? Bot.label(for: room.host, in: bots) : nil)
                        }
                    }
                }
            } header: {
                sectionHeader("Groupes")
            }
        }
    }

    // MARK: - Bots

    private var botMenu: some View {
        Menu {
            Picker("Bots", selection: Binding(get: { filter }, set: { filterStorage = $0.storage })) {
                Text("Tous les bots").tag(BotFilter.all)
                Text(Bot.principalName).tag(BotFilter.principal)
                ForEach(bots) { bot in
                    Text(bot.name).tag(BotFilter.bot(bot.profile))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(filter.title(bots: bots))
                    .textRole(.wordmark)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.inkTertiary)
            }
            .frame(minHeight: Theme.target)
            .contentShape(.rect)
        }
        .tint(Theme.ink)
        .accessibilityLabel("Filtrer par bot : \(filter.title(bots: bots))")
    }

    /// « Bot Chat » de chaque bot affiche : la conversation principale, epinglee.
    @ViewBuilder
    private var pinnedSection: some View {
        let pinned = visibleConversations.filter(\.isBotChat)
        if !pinned.isEmpty {
            Section {
                ForEach(pinned) { conversation in
                    panelRow {
                        Button {
                            onSelect(conversation)
                            close()
                        } label: {
                            row(conversation, showsProject: false)
                        }
                        .foregroundStyle(Theme.ink)
                    }
                }
            } header: {
                sectionHeader("Épinglées")
            }
        }
    }

    // MARK: - Projets

    @ViewBuilder
    private var projectsSection: some View {
        if !store.projects.isEmpty {
            Section {
                ForEach(store.projects) { project in
                    panelRow {
                        NavigationLink(value: project.id) {
                            ProjectRow(project: project, count: store.conversations(in: project.id).count)
                        }
                        .swipeActions {
                            Button("Modifier", systemImage: "pencil") { editing = .existing(project) }
                                .tint(Theme.tint)
                        }
                    }
                }
            } header: {
                sectionHeader("Projets")
            }
        }
    }

    @ViewBuilder
    private func projectDetail(_ id: UUID) -> some View {
        if let project = store.project(id: id) {
            List {
                if let folder = project.folder {
                    Text(folder)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.inkTertiary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                let tasks = store.conversations(in: id)
                taskSections(tasks, showsProject: false)
                if tasks.isEmpty {
                    Text("Aucune tâche dans ce projet.")
                        .textRole(.meta)
                        .foregroundStyle(Theme.inkTertiary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle(project.name)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Modifier le projet", systemImage: "pencil") { editing = .existing(project) }
                    Button("Nouvelle tâche dans le projet", systemImage: "square.and.pencil") {
                        onNew(id)
                        close()
                    }
                }
            }
        } else {
            EmptyState(symbol: "folder", title: "Projet supprimé")
        }
    }

    // MARK: - Taches

    @ViewBuilder
    private func taskSections(_ conversations: [Conversation], showsProject: Bool = true) -> some View {
        ForEach(TaskHistory.sections(searched(conversations))) { section in
            Section {
                ForEach(section.conversations) { conversation in
                    panelRow {
                    Button {
                        onSelect(conversation)
                        close()
                    } label: {
                        row(conversation, showsProject: showsProject)
                    }
                    .foregroundStyle(Theme.ink)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Supprimer", systemImage: "trash", role: .destructive) {
                            pendingAction = .delete(conversation.id)
                        }
                        Button("Renommer", systemImage: "pencil") { beginRename(conversation) }
                            .tint(Theme.tint)
                    }
                    .contextMenu {
                        Button("Renommer", systemImage: "pencil") { beginRename(conversation) }
                        if conversation.sessionID != nil {
                            Button("Dupliquer", systemImage: "plus.square.on.square") { duplicate(conversation) }
                                .disabled(busyIDs.contains(conversation.id))
                            Button("Modèle…", systemImage: "cpu") { pendingAction = .model(conversation.id) }
                        }
                        if !store.projects.isEmpty, conversation.profile == nil {
                            Menu("Ranger dans un projet", systemImage: "folder") {
                                ProjectPicker(projects: store.projects, selection: conversation.projectID) {
                                    store.move(conversationID: conversation.id, to: $0)
                                }
                            }
                        }
                        Button("Supprimer", systemImage: "trash", role: .destructive) {
                            pendingAction = .delete(conversation.id)
                        }
                    }
                    }
                }
            } header: {
                sectionHeader(title(section.period))
            }
        }
    }

    // MARK: - Recherche et actions

    private struct SearchKey: Equatable {
        let query: String
        let count: Int
        let latest: Date?
    }

    /// Conversations retenues par la recherche en cours.
    private func searched(_ conversations: [Conversation]) -> [Conversation] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let hits = searchHits else { return conversations }
        return conversations.filter { hits.contains($0.id) }
    }

    /// Recherche sur un instantane, hors du thread principal, apres une courte pause de frappe.
    private func runSearch() async {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            searchHits = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let entries = store.conversations.map(SessionSearch.Entry.init)
        if let hits = await SessionSearch.search(entries, query: query) { searchHits = hits }
    }

    private func beginRename(_ conversation: Conversation) {
        renameText = conversation.title
        pendingAction = .rename(conversation.id)
    }

    private func duplicate(_ conversation: Conversation) {
        busyIDs.insert(conversation.id)
        Task {
            let result = await SessionActions.fork(id: conversation.id, store: store)
            busyIDs.remove(conversation.id)
            actionError = result.error
        }
    }

    private func title(_ period: TaskHistory.Period) -> String {
        switch period {
        case .today: "Aujourd’hui"
        case .yesterday: "Hier"
        case .week: "7 derniers jours"
        case .older: "Plus ancien"
        }
    }

    private func row(_ conversation: Conversation, showsProject: Bool) -> some View {
        let current = conversation.id == currentID
        let project = showsProject ? store.project(id: conversation.projectID) : nil
        let showsBot = conversation.profile != nil && (filter == .all || conversation.isBotChat)
        let showsModel = conversation.displayModel != nil
            && (conversation.lockedModel != nil || !(showsProject && project != nil))
        return HStack(alignment: .top, spacing: 10) {
            StateMark(state: conversation.state)
                .font(.system(size: 14, weight: .medium))
                .frame(width: markWidth, alignment: .center)
                .padding(.top, 2)
                .accessibilityLabel(Text(conversation.state.label))
            VStack(alignment: .leading, spacing: 3) {
                Text(conversation.title)
                    .textRole(current ? .uiStrong : .ui)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    if conversation.isBotChat {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .accessibilityLabel("Épinglée")
                    } else if conversation.isFromMac {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 10))
                            .accessibilityLabel("Conversation du Mac")
                    }
                    Text(conversation.updatedAt, format: stamp(conversation.updatedAt))
                        .monospacedDigit()
                        .lineLimit(1)
                    if conversation.displayedMessageCount > 0 {
                        Text(verbatim: "·")
                        Text(SessionFormat.messageCount(conversation.displayedMessageCount)).lineLimit(1)
                    }
                    if conversation.pendingTitle != nil {
                        Image(systemName: "icloud.slash")
                            .font(.system(size: 10))
                            .accessibilityLabel("Titre non envoyé au Mac")
                    }
                    Spacer(minLength: 4)
                    if let number = conversation.number {
                        Text(TaskFormat.number(number))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                    }
                }
                .textRole(.caption)
                .foregroundStyle(Theme.inkTertiary)
                if showsBot || project != nil || showsModel {
                    HStack(spacing: 5) {
                        if showsBot {
                            Text(Bot.label(for: conversation.profile, in: bots))
                                .foregroundStyle(Theme.brandInk)
                                .lineLimit(1)
                        }
                        if let project {
                            if showsBot { Text(verbatim: "·") }
                            Text(project.name).lineLimit(1)
                        }
                        if showsModel {
                            if showsBot || project != nil { Text(verbatim: "·") }
                            SessionModelLabel(conversation: conversation)
                        }
                    }
                    .textRole(.caption)
                    .foregroundStyle(Theme.inkTertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: Theme.target, alignment: .leading)
        .background(current ? Theme.selected : Color.clear, in: .rect(cornerRadius: Theme.Radius.control))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    /// Heure pour aujourd'hui et hier, date au-dela.
    private func stamp(_ date: Date) -> Date.FormatStyle { shortStamp(date) }
}

/// Ligne de groupe du panneau : meme grammaire que les taches (icone, nom, meta).
private struct PanelGroupRow: View {
    let room: GroupRoom
    let hostLabel: String?
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth = 22.0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "person.3.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: iconWidth, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(room.name).textRole(.ui).foregroundStyle(Theme.ink).lineLimit(2)
                HStack(spacing: 5) {
                    if let hostLabel {
                        Text(hostLabel).foregroundStyle(Theme.brandInk).lineLimit(1)
                        Text(verbatim: "·")
                    }
                    Text(room.detailSummary).lineLimit(1)
                }
                .textRole(.caption)
                .foregroundStyle(Theme.inkTertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(minHeight: Theme.target, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
