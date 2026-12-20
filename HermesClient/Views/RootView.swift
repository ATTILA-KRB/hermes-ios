import SwiftUI

/// Destinations du rail, comme sur le desktop : la conversation est l'accueil, les pages sont des
/// lieux durables, les réglages une tâche courte (feuille).
enum ShellDestination: String, CaseIterable, Identifiable {
    case chat, agents, rooms, routines, capabilities, kanban, mac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: "Chat"
        case .agents: "Agents"
        case .rooms: "Salles"
        case .routines: "Routines"
        case .capabilities: "Capacités"
        case .kanban: "Kanban"
        case .mac: "Mac"
        }
    }

    var symbol: String {
        switch self {
        case .chat: "bubble.left"
        case .agents: "person.2"
        case .rooms: "person.3"
        case .routines: "clock.arrow.2.circlepath"
        case .capabilities: "sparkles"
        case .kanban: "rectangle.split.3x1"
        case .mac: "desktopcomputer"
        }
    }

    /// Libellé lu par VoiceOver (le rail n'affiche qu'un mot).
    var accessibilityTitle: String {
        switch self {
        case .chat: "Conversations"
        case .routines: "Tâches planifiées"
        case .capabilities: "Skills, outils et modèles"
        case .kanban: "Kanban et gestion du Mac"
        case .mac: "État du Mac"
        default: title
        }
    }
}

/// Ce que la coquille offre aux écrans : ouvrir le menu, changer de lieu.
struct ShellActions {
    /// Menu latéral ancré (iPad large) : pas de bouton de menu.
    var isDocked = true
    var openMenu: () -> Void = {}
    var go: (ShellDestination) -> Void = { _ in }
    var openRoom: (GroupRoom) -> Void = { _ in }
    var openSettings: () -> Void = {}
}

private struct ShellActionsKey: EnvironmentKey {
    static let defaultValue = ShellActions()
}

extension EnvironmentValues {
    var shell: ShellActions {
        get { self[ShellActionsKey.self] }
        set { self[ShellActionsKey.self] = newValue }
    }
}

/// Bouton de menu de la bande supérieure. Absent quand le menu est ancré.
struct ShellMenuButton: View {
    @Environment(\.shell) private var shell

    var body: some View {
        if !shell.isDocked {
            Button("Menu", systemImage: "sidebar.left") { shell.openMenu() }
        }
    }
}

extension View {
    /// Bande d'une page de la coquille : bouton de menu en tête.
    func shellBand() -> some View {
        toolbar { ToolbarItem(placement: .topBarLeading) { ShellMenuButton() } }
    }
}

/// Racine : une scène (la conversation ou une page) et, à gauche, le côté gauche du desktop
/// (rail des lieux + panneau des conversations) : tiroir sur iPhone, ancré sur iPad large.
struct RootView: View {
    @ObservedObject var store: ConversationStore
    @StateObject private var viewModel: ChatViewModel
    @ObservedObject private var markers = ReadMarkers.shared
    @State private var destination: ShellDestination = .chat
    @State private var menuOpen = false
    @State private var dragOffset: CGFloat = 0
    @State private var showsSettings = false
    @State private var roomPath: [GroupRoom] = []
    @AppStorage(AppSettings.baseURLKey) private var baseURL = ""
    @AppStorage(AppSettings.botsKey) private var botsData: Data?
    @AppStorage(NavBotChoice.storageKey) private var storedProfile = ""
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: ConversationStore) {
        self.store = store
        _viewModel = StateObject(wrappedValue: ChatViewModel(store: store))
        #if DEBUG
        // Lancement de capture : `-shell.destination routines` ouvre directement une page.
        if let raw = UserDefaults.standard.string(forKey: "shell.destination"),
           let start = ShellDestination(rawValue: raw) {
            _destination = State(initialValue: start)
        }
        _menuOpen = State(initialValue: UserDefaults.standard.bool(forKey: "shell.menu"))
        #endif
    }

    private var isConfigured: Bool { HermesAPIClient.normalizedBaseURL(baseURL) != nil }
    private var isDocked: Bool { sizeClass == .regular && isConfigured }
    private var bots: [Bot] { Bot.decode(botsData) }
    private var macProfile: String? { NavBotChoice.resolve(NavBotChoice.profile(fromStored: storedProfile), bots: bots) }

    var body: some View {
        GeometryReader { proxy in
            let width = Self.menuWidth(container: proxy.size.width, docked: isDocked)
            Group {
                if isDocked {
                    HStack(spacing: 0) {
                        menu.frame(width: width)
                        Rectangle().fill(Theme.hairline).frame(width: 1).ignoresSafeArea()
                        stage
                    }
                } else {
                    drawerLayout(width: width)
                }
            }
        }
        .background(Theme.stage.ignoresSafeArea())
        .environment(\.shell, actions)
        .safeAreaInset(edge: .top, spacing: 0) { NavSaveErrorBanner(cause: store.lastSaveError) }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        #if DEBUG
        // Lancement de capture : `-shell.open 1` rouvre la conversation la plus recente, `2` la suivante…
        .task {
            let index = UserDefaults.standard.integer(forKey: "shell.open")
            guard index > 0 else { return }
            await SessionSync.refresh(store: store)
            if store.conversations.count >= index { viewModel.open(store.conversations[index - 1]) }
        }
        #endif
        .onChange(of: destination) { _, new in if new == .chat { markCurrentBotSeen() } }
        .onChange(of: viewModel.messages) { _, _ in if destination == .chat { markCurrentBotSeen() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active, destination == .chat { markCurrentBotSeen() } }
        .onReceive(NotificationCenter.default.publisher(for: RunNotifier.openTask)) { _ in
            destination = .chat
            setMenu(false)
        }
    }

    /// Largeur du côté gauche : celle de la feuille compacte du desktop (rail compris).
    static func menuWidth(container: CGFloat, docked: Bool) -> CGFloat {
        docked ? 372 : min(372, max(280, container - 52))
    }

    private var actions: ShellActions {
        ShellActions(
            isDocked: isDocked || !isConfigured,
            openMenu: { setMenu(true) },
            go: { go($0) },
            openRoom: { room in
                roomPath = [room]
                go(.rooms)
            },
            openSettings: { showsSettings = true })
    }

    private func go(_ new: ShellDestination) {
        destination = new
        setMenu(false)
    }

    private func setMenu(_ open: Bool) {
        if open {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        withAnimation(reduceMotion ? nil : Theme.drawer) {
            menuOpen = open
            dragOffset = 0
        }
    }

    // MARK: - Tiroir (iPhone)

    private func drawerLayout(width: CGFloat) -> some View {
        // 0 = fermé, 1 = ouvert ; suit le doigt pendant le geste.
        let progress = min(1, max(0, (menuOpen ? 1 : 0) + dragOffset / width))
        return ZStack(alignment: .leading) {
            stage
                .accessibilityHidden(menuOpen)
            if progress > 0 {
                Color.black.opacity(0.5 * progress)
                    .ignoresSafeArea()
                    .onTapGesture { setMenu(false) }
                    .accessibilityLabel("Fermer le menu")
                    .accessibilityAddTraits(.isButton)
            }
            menu
                .frame(width: width)
                .offset(x: (progress - 1) * width)
                .accessibilityHidden(!menuOpen)
                .accessibilityAddTraits(.isModal)
            // Bord gauche : ouvre le menu en glissant, seulement sur la conversation (les pages
            // empilent des écrans et gardent le retour par glissement du système).
            if !menuOpen, destination == .chat, isConfigured {
                Color.clear
                    .frame(width: 18)
                    .contentShape(.rect)
                    .ignoresSafeArea()
                    .gesture(drag(width: width))
                    .accessibilityHidden(true)
            }
        }
        .gesture(menuOpen ? drag(width: width) : nil)
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let x = value.translation.width
                dragOffset = menuOpen ? min(0, x) : max(0, x)
            }
            .onEnded { value in
                let projected = value.predictedEndTranslation.width
                setMenu(menuOpen ? projected > -width / 3 : projected > width / 3)
            }
    }

    // MARK: - Côté gauche : rail + panneau

    private var menu: some View {
        HStack(spacing: 0) {
            rail
            Rectangle().fill(Theme.hairline).frame(width: 1)
            ConversationListView(
                store: store,
                currentID: viewModel.conversationID,
                onSelect: { conversation in
                    viewModel.open(conversation)
                    go(.chat)
                },
                onDelete: viewModel.conversationsDeleted,
                onNew: { project in
                    viewModel.newConversation(in: project)
                    go(.chat)
                },
                onProjectDeleted: viewModel.projectDeleted,
                embedded: true
            )
        }
        .background(Theme.canvas.ignoresSafeArea())
    }

    private var rail: some View {
        VStack(spacing: 4) {
            ForEach(ShellDestination.allCases) { item in
                RailButton(title: item.title, symbol: item.symbol, selected: item == destination,
                           badge: item == .agents ? totalUnreadBots : 0) { go(item) }
                    .accessibilityLabel(item.accessibilityTitle)
            }
            Spacer(minLength: 8)
            RailButton(title: "Réglages", symbol: "gearshape", selected: false, badge: 0) {
                setMenu(false)
                showsSettings = true
            }
        }
        .padding(.vertical, 10)
        .frame(width: Theme.railWidth)
        .frame(maxHeight: .infinity)
    }

    // MARK: - Scène

    private var stage: some View {
        ZStack {
            // La conversation reste montée : y revenir ne perd ni le brouillon ni la position.
            ChatView(store: store, viewModel: viewModel)
                .opacity(destination == .chat ? 1 : 0)
                .allowsHitTesting(destination == .chat)
                .accessibilityHidden(destination != .chat)
            if destination != .chat {
                page.background(Theme.stage.ignoresSafeArea())
            }
        }
    }

    @ViewBuilder private var page: some View {
        switch destination {
        case .chat:
            EmptyView()
        case .agents:
            BotsPage(store: store, onOpen: openBot)
        case .rooms:
            RoomsPage(path: $roomPath)
        case .routines:
            macPage { CronJobsView(profile: macProfile) }
        case .capabilities:
            macPage { CapabilitiesPage(profile: macProfile) }
        case .kanban:
            NavigationStack { ManagementView(embedded: true).shellBand() }
        case .mac:
            macPage { MacStatusView(profile: macProfile) }
        }
    }

    /// Page qui lit le Mac d'un bot : bande avec menu et choix du bot.
    private func macPage(@ViewBuilder _ content: () -> some View) -> some View {
        NavigationStack {
            content()
                .id(macProfile ?? "")
                .shellBand()
                .toolbar {
                    if NavBotChoice.showsPicker(bots: bots) {
                        ToolbarItem(placement: .topBarTrailing) { macProfileMenu }
                    }
                }
        }
    }

    private var macProfileMenu: some View {
        Menu {
            Picker("Bot", selection: Binding(get: { macProfile }, set: { storedProfile = NavBotChoice.stored($0) })) {
                ForEach(NavBotChoice.options(bots: bots), id: \.profile) { option in
                    Text(option.name).tag(option.profile)
                }
            }
        } label: {
            Label(Bot.label(for: macProfile, in: bots), systemImage: "person.crop.circle")
        }
        .accessibilityLabel("Bot : \(Bot.label(for: macProfile, in: bots))")
    }

    // MARK: - Bots

    private var totalUnreadBots: Int {
        let profiles: [String?] = [nil] + bots.map(\.profile)
        return profiles.reduce(0) { $0 + markers.unreadCount(profile: $1, in: store.conversations) }
    }

    /// Ouvre le Bot Chat du bot (ou sa conversation la plus recente) ; sans conversation, une nouvelle tache.
    private func openBot(_ summary: BotSummary) {
        if let id = summary.conversationID, let conversation = store.conversation(id: id) {
            viewModel.open(conversation)
        } else {
            viewModel.newConversation(bot: .some(summary.profile))
        }
        markers.markSeen(profile: summary.profile)
        go(.chat)
    }

    private func markCurrentBotSeen() {
        markers.markSeen(profile: viewModel.profile)
    }
}

/// Entrée du rail : pictogramme et un mot. Sélection : couche d'encre, pas de couleur.
private struct RailButton: View {
    let title: String
    let symbol: String
    let selected: Bool
    let badge: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 32)
                    .background(selected ? Theme.layer(10) : .clear, in: .rect(cornerRadius: Theme.Radius.control))
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Circle().fill(Theme.brandInk).frame(width: 8, height: 8).offset(x: -4, y: 2)
                        }
                    }
                Text(title)
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? Theme.ink : Theme.inkTertiary)
            .frame(width: Theme.railWidth, height: 54)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(badge > 0 ? NavText.count(badge, "non lu", "non lus") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Skills, outils et modèles du Mac : une page, trois onglets (comme « Capabilities » sur le desktop).
struct CapabilitiesPage: View {
    enum Tab: Hashable { case skills, toolsets, models }

    let profile: String?
    @State private var tab: Tab = .skills

    var body: some View {
        VStack(spacing: 0) {
            PageTabs(tabs: [(.skills, "Skills"), (.toolsets, "Outils"), (.models, "Modèles")], selection: $tab)
            switch tab {
            case .skills: SkillsView(profile: profile)
            case .toolsets: ToolsetsView(profile: profile)
            case .models: ModelOptionsView(profile: profile)
            }
        }
        .navigationTitle("Capacités")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Bandeau non bloquant : l'écriture sur disque a échoué (la cause est affichée).
struct NavSaveErrorBanner: View {
    let cause: String?

    var body: some View {
        if let message = NavText.saveErrorMessage(cause) {
            Label {
                Text(message).textRole(.meta).foregroundStyle(Theme.ink)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.caution)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.margin)
            .padding(.vertical, 8)
            .background(Theme.floating)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
        }
    }
}
