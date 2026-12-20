import Foundation

/// Historique des conversations et projets, sauvegardes en JSON dans Application Support.
@MainActor
final class ConversationStore: ObservableObject {
    /// Plus recentes en premier.
    @Published private(set) var conversations: [Conversation] = []
    /// Ordre alphabetique.
    @Published private(set) var projects: [Project] = []

    private let fileURL: URL?
    private let projectsURL: URL?
    private let defaults: UserDefaults?
    /// Dernier numero attribue ; persiste pour qu'un numero supprime ne soit pas reattribue.
    private var lastNumber = 0
    /// Echec de la derniere ecriture sur disque (nil si tout va bien) ; la suivante reessaiera.
    @Published private(set) var lastSaveError: String?
    /// Fichiers dont la lecture a echoue alors qu'ils existent : on n'y ecrit rien tant qu'une
    /// lecture n'a pas reussi (sinon l'historique serait ecrase par une liste vide).
    private var conversationsBlocked = false
    private var projectsBlocked = false
    private var saveErrors: [String: String] = [:]

    static let counterKey = "hermes.taskCounter"

    /// Magasin de l'app, partage avec l'actualisation en arriere-plan.
    static let shared = ConversationStore()

    /// `fileURL` a nil garde l'historique en memoire seulement (apercus, tests).
    /// `defaults` conserve le compteur de numeros ; par defaut, seulement si l'historique est sur disque.
    init(fileURL: URL? = ConversationStore.defaultFileURL, defaults: UserDefaults? = nil) {
        self.fileURL = fileURL
        // A cote de l'historique : conversations.projects.json.
        projectsURL = fileURL?.deletingPathExtension().appendingPathExtension("projects.json")
        self.defaults = defaults ?? (fileURL == nil ? nil : .standard)
        // Ecritures encore en cours d'un precedent magasin sur le meme fichier : on les attend.
        if let fileURL { StoreFileWriter.writer(for: fileURL).flush() }
        if let projectsURL { StoreFileWriter.writer(for: projectsURL).flush() }
        let loaded = Self.load(from: fileURL)
        conversations = loaded.items
        conversationsBlocked = loaded.blocked
        let loadedProjects = Self.loadProjects(from: projectsURL)
        projects = loadedProjects.items
        projectsBlocked = loadedProjects.blocked
        lastNumber = max(self.defaults?.integer(forKey: Self.counterKey) ?? 0,
                         conversations.compactMap(\.number).max() ?? 0)
        hiddenSessionIDs = Set(self.defaults?.stringArray(forKey: Self.hiddenSessionsKey) ?? [])
        for url in [fileURL, projectsURL].compactMap({ $0 }) { StoreFileIO.excludeFromBackup(url) }
        numberLegacyConversations()
    }

    /// Numero que recevra la prochaine tache enregistree.
    var nextNumber: Int { lastNumber + 1 }

    nonisolated static var defaultFileURL: URL? {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("conversations.json")
    }

    nonisolated static let interruptedText = "Réponse interrompue (app fermée)."

    func conversation(id: UUID) -> Conversation? {
        conversations.first { $0.id == id }
    }

    /// Ajoute ou met a jour une conversation, puis la remonte en tete de liste.
    /// Sans changement de contenu, ni `updatedAt` ni l'ordre ne bougent et rien n'est ecrit.
    func upsert(_ conversation: Conversation) {
        var updated = conversation
        let existing = conversations.first { $0.id == conversation.id }
        if updated.number == nil {
            updated.number = existing?.number ?? takeNumber()
        }
        if let existing {
            updated.updatedAt = existing.updatedAt
            guard updated != existing else { return }
        }
        updated.updatedAt = Date()
        conversations.removeAll { $0.id == conversation.id }
        conversations.insert(updated, at: 0)
        save()
    }

    /// Supprime de l'app. Les sessions du Mac correspondantes ne sont pas effacees du Mac,
    /// seulement ecartees des prochaines synchros.
    func delete(ids: Set<UUID>) {
        let removed = conversations.filter { ids.contains($0.id) }
        hiddenSessionIDs.formUnion(removed.flatMap(\.hiddenSessionKeys))
        defaults?.set(Array(hiddenSessionIDs), forKey: Self.hiddenSessionsKey)
        conversations.removeAll { ids.contains($0.id) }
        save()
    }

    // MARK: - Synchro avec le Mac

    /// Sessions du Mac supprimees dans l'app : jamais reimportees (`Conversation.hiddenKey`).
    private(set) var hiddenSessionIDs: Set<String> = []
    static let hiddenSessionsKey = "hermes.hiddenSessions"

    /// Une reponse vient d'etre demandee sans que le Mac ait encore renvoye son run :
    /// sa session, deja listee par le Mac, ne doit pas etre importee en double.
    var hasRunBeingStarted: Bool {
        conversations.contains { $0.messages.contains { $0.isStreaming && $0.runID == nil } }
    }

    /// Fusionne la liste des sessions du Mac : nouvelles conversations importees (fil charge a
    /// l'ouverture), conversations deja importees mises a jour. Les conversations creees dans l'app
    /// ne sont jamais dupliquees. `profile` : bot dont viennent les sessions (nil : principal) ;
    /// la comparaison se fait au sein de ce bot seulement. Renvoie le nombre de conversations
    /// ajoutees ou modifiees.
    @discardableResult
    func mergeRemoteSessions(_ sessions: [RemoteSession], profile: String? = nil) -> Int {
        let skipNew = hasRunBeingStarted
        var known: [String: Int] = [:]
        for (index, conversation) in conversations.enumerated() where conversation.profile == profile {
            for id in conversation.knownSessionIDs { known[id] = index }
        }
        var changed = 0
        var additions: [Conversation] = []
        var emptied: Set<UUID> = []
        for session in sessions
        where !hiddenSessionIDs.contains(Conversation.hiddenKey(sessionID: session.id, profile: profile)) {
            if let index = known[session.id] {
                // Conversation de l'app : le Mac n'en est que le miroir.
                guard conversations[index].isFromMac,
                      conversations[index].sessionID == session.id
                else { continue }
                // Session restee vide sur le Mac, importee avant que l'app ne les ignore.
                if session.messageCount == 0, conversations[index].messages.isEmpty {
                    emptied.insert(conversations[index].id)
                    continue
                }
                var c = conversations[index]
                let streaming = c.messages.contains(where: \.isStreaming)
                if c.remoteMessageCount != session.messageCount, !streaming { c.needsReload = true }
                c.remoteMessageCount = session.messageCount
                if let pending = c.pendingTitle {
                    // Titre pas encore confirme par le Mac : on le garde jusqu'a ce que le Mac l'affiche.
                    if session.displayTitle == pending || session.displayTitle == Self.shortened(pending) {
                        c.pendingTitle = nil
                        c.title = session.displayTitle
                    }
                } else {
                    c.title = session.displayTitle
                }
                if session.lastActive > c.updatedAt { c.updatedAt = session.lastActive }
                if c != conversations[index] {
                    conversations[index] = c
                    changed += 1
                }
            } else if !skipNew, session.messageCount > 0 {
                // Une session vide (onglet ouvert puis laisse sur le desktop) n'est pas une tache.
                additions.append(Conversation(
                    title: session.displayTitle, createdAt: session.startedAt, updatedAt: session.lastActive,
                    sessionID: session.id, source: session.source,
                    remoteMessageCount: session.messageCount, needsReload: true, profile: profile))
            }
        }
        if !emptied.isEmpty {
            conversations.removeAll { emptied.contains($0.id) }
            changed += emptied.count
        }
        // Numeros attribues de la plus ancienne a la plus recente.
        for var conversation in additions.sorted(by: { $0.createdAt < $1.createdAt }) {
            conversation.number = takeNumber()
            conversations.append(conversation)
            changed += 1
        }
        guard changed > 0 else { return 0 }
        conversations.sort { $0.updatedAt > $1.updatedAt }
        save()
        return changed
    }

    private static func shortened(_ title: String) -> String {
        title.count > 60 ? String(title.prefix(60)) + "…" : title
    }

    // MARK: - Actions sur une conversation (lot sessions)

    /// Renomme localement, sans remonter la conversation. `pending` : le Mac n'a pas (encore) le nouveau titre.
    func setTitle(id: UUID, title: String, pending: Bool) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].title = title
        conversations[index].pendingTitle = pending ? title : nil
        save()
    }

    /// Retient le modele verrouille sur le Mac pour la session de la conversation.
    func setLockedModel(id: UUID, provider: String, model: String) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].lockedProvider = provider
        conversations[index].lockedModel = model
        save()
    }

    /// Ajoute la copie (fork) d'une conversation du Mac. Sans doublon : si la synchro a deja importe
    /// cette session, la conversation existante est renvoyee. Le fil est charge a l'ouverture.
    @discardableResult
    func insertFork(of sourceID: UUID, remote: RemoteSession) -> Conversation? {
        guard let source = conversation(id: sourceID) else { return nil }
        if let existing = conversations.first(where: {
            $0.profile == source.profile && $0.knownSessionIDs.contains(remote.id)
        }) { return existing }
        var copy = Conversation(
            title: remote.displayTitle, createdAt: remote.startedAt, updatedAt: Date(),
            projectID: source.projectID, sessionID: remote.id, source: remote.source,
            remoteMessageCount: remote.messageCount, needsReload: true, profile: source.profile)
        copy.lockedModel = source.lockedModel
        copy.lockedProvider = source.lockedProvider
        copy.number = takeNumber()
        conversations.insert(copy, at: 0)
        save()
        return copy
    }

    /// Remplace le fil d'une conversation par celui du Mac, sans la remonter dans la liste.
    func replaceTranscript(conversationID: UUID, messages: [ChatMessage]) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }),
              !conversations[index].messages.contains(where: \.isStreaming)
        else { return }
        conversations[index].messages = messages
        conversations[index].needsReload = false
        save()
    }

    // MARK: - Projets

    func project(id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func conversations(in projectID: UUID?) -> [Conversation] {
        conversations.filter { $0.projectID == projectID }
    }

    /// Conversations d'un filtre de bots, Bot Chat d'abord.
    func conversations(matching filter: BotFilter) -> [Conversation] {
        let matching = conversations.filter(filter.includes)
        return matching.filter(\.isBotChat) + matching.filter { !$0.isBotChat }
    }

    /// Retire de l'app les conversations d'un bot supprime des reglages, sans les masquer :
    /// un bot ajoute de nouveau retrouve ses sessions.
    func removeConversations(ofBot profile: String) {
        let before = conversations.count
        conversations.removeAll { $0.profile == profile }
        if conversations.count != before { save() }
    }

    /// Cree ou met a jour un projet.
    func save(_ project: Project) {
        var cleaned = project
        cleaned.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.path = project.folder
        guard !cleaned.name.isEmpty else { return }
        projects.removeAll { $0.id == project.id }
        projects.append(cleaned)
        sortProjects()
        saveProjects()
    }

    /// Supprime le projet ; ses taches sont conservees, sans projet.
    func deleteProject(id: UUID) {
        projects.removeAll { $0.id == id }
        var changed = false
        for index in conversations.indices where conversations[index].projectID == id {
            conversations[index].projectID = nil
            changed = true
        }
        saveProjects()
        if changed { save() }
    }

    /// Range une tache dans un projet (ou la sort de tout projet) sans changer sa date.
    func move(conversationID: UUID, to projectID: UUID?) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        conversations[index].projectID = projectID
        save()
    }

    /// Ajoute les projets absents (meme dossier ou meme nom) ; renvoie le nombre ajoute.
    @discardableResult
    func importProjects(_ incoming: [Project]) -> Int {
        var added = 0
        for project in incoming {
            let exists = projects.contains {
                ($0.folder != nil && $0.folder == project.folder)
                    || $0.name.localizedCaseInsensitiveCompare(project.name) == .orderedSame
            }
            guard !exists, !project.name.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            projects.append(project)
            added += 1
        }
        if added > 0 {
            sortProjects()
            saveProjects()
        }
        return added
    }

    private func sortProjects() {
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Executions en cours sur le Mac

    /// Reponses dont l'execution tourne (ou a tourne) sur le Mac sans que l'app en ait vu la fin.
    var pendingRuns: [(conversationID: UUID, messageID: UUID, runID: String, profile: String?)] {
        conversations.flatMap { conversation in
            conversation.messages.compactMap { message in
                message.isResumable ? (conversation.id, message.id, message.runID!, conversation.profile) : nil
            }
        }
    }

    /// Fige une reponse sur l'issue de son execution, constatee hors de l'ecran de chat.
    func settle(conversationID: UUID, messageID: UUID, outcome: RunOutcome) {
        guard let c = conversations.firstIndex(where: { $0.id == conversationID }),
              let m = conversations[c].messages.firstIndex(where: { $0.id == messageID }),
              conversations[c].messages[m].isStreaming
        else { return }
        conversations[c].messages[m].settle(outcome, at: nil)
        save()
    }

    // MARK: - Numeros

    private func takeNumber() -> Int {
        lastNumber += 1
        defaults?.set(lastNumber, forKey: Self.counterKey)
        return lastNumber
    }

    /// Les sauvegardes d'avant la numerotation recoivent un numero, de la plus ancienne a la plus recente.
    private func numberLegacyConversations() {
        let legacy = conversations.filter { $0.number == nil }.sorted { $0.createdAt < $1.createdAt }
        guard !legacy.isEmpty else { return }
        for conversation in legacy {
            guard let index = conversations.firstIndex(where: { $0.id == conversation.id }) else { continue }
            conversations[index].number = takeNumber()
        }
        save()
    }

    // MARK: - Fichiers

    private func save() {
        if let fileURL, canWrite(conversations: true) {
            enqueue(conversations, to: fileURL)
        }
        // Widgets : seulement pour l'historique reel de l'app (pas les magasins de test/apercu).
        if fileURL == Self.defaultFileURL { WidgetBridge.publish(conversations) }
    }

    private func saveProjects() {
        if let projectsURL, canWrite(conversations: false) {
            enqueue(projects, to: projectsURL)
        }
    }

    /// Termine toutes les ecritures en cours (passage en arriere-plan, avant de relire le fichier).
    func flush() {
        for url in [fileURL, projectsURL].compactMap({ $0 }) {
            let writer = StoreFileWriter.writer(for: url)
            writer.flush()
            // Un fichier suspendu (lecture impossible) garde son message : aucune ecriture n'a eu lieu.
            let suspended = url == fileURL ? conversationsBlocked : projectsBlocked
            if !suspended { saveErrors[url.lastPathComponent] = writer.lastError?.localizedDescription }
        }
        refreshSaveError()
    }

    private func refreshSaveError() {
        lastSaveError = saveErrors.values.sorted().first
    }

    private struct Box<T>: @unchecked Sendable { let value: T }

    private func enqueue<T: Encodable>(_ value: T, to url: URL) {
        let box = Box(value: value)
        let name = url.lastPathComponent
        StoreFileWriter.writer(for: url).enqueue({ try JSONEncoder().encode(box.value) }) { [weak self] error in
            let message = error?.localizedDescription
            Task { @MainActor in
                self?.saveErrors[name] = message
                self?.refreshSaveError()
            }
        }
    }

    /// Ecriture autorisee ? Si la lecture avait echoue, on retente : en cas de succes, les
    /// elements du disque absents de la memoire sont repris puis l'ecriture est permise.
    private func canWrite(conversations isConversations: Bool) -> Bool {
        let blocked = isConversations ? conversationsBlocked : projectsBlocked
        guard blocked else { return true }
        if isConversations, let fileURL {
            let retry = Self.load(from: fileURL)
            guard !retry.blocked else { return report(blockedFile: fileURL) }
            let known = Set(conversations.map(\.id))
            conversations += retry.items.filter { !known.contains($0.id) }
            conversations.sort { $0.updatedAt > $1.updatedAt }
            conversationsBlocked = false
        } else if let projectsURL {
            let retry = Self.loadProjects(from: projectsURL)
            guard !retry.blocked else { return report(blockedFile: projectsURL) }
            let known = Set(projects.map(\.id))
            projects += retry.items.filter { !known.contains($0.id) }
            sortProjects()
            projectsBlocked = false
        }
        return true
    }

    private func report(blockedFile url: URL) -> Bool {
        saveErrors[url.lastPathComponent] = "Lecture impossible (données protégées ?) : sauvegarde suspendue."
        refreshSaveError()
        return false
    }

    /// `blocked` : fichier present mais illisible, ecriture a suspendre.
    private static func loadProjects(from url: URL?) -> (items: [Project], blocked: Bool) {
        guard let url else { return ([], false) }
        let result = StoreFileIO.load(Project.self, from: url)
        switch result.status {
        case .missing: return ([], false)
        case .unreadable: return ([], true)
        case .corrupt: StoreFileIO.backUpCorrupt(url)
        case let .read(lost): if lost > 0 { StoreFileIO.backUpCorrupt(url) }
        }
        return (result.items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, false)
    }

    private static func load(from fileURL: URL?) -> (items: [Conversation], blocked: Bool) {
        guard let fileURL else { return ([], false) }
        let result = StoreFileIO.load(Conversation.self, from: fileURL)
        switch result.status {
        case .missing: return ([], false)
        case .unreadable: return ([], true)
        case .corrupt: StoreFileIO.backUpCorrupt(fileURL)
        case let .read(lost): if lost > 0 { StoreFileIO.backUpCorrupt(fileURL) }
        }
        var conversations = result.items
        // Une reponse interrompue par la fermeture de l'app ne doit pas rester "en cours",
        // sauf si elle s'execute sur le Mac (`runID`) : l'app en reprendra le resultat.
        for c in conversations.indices {
            for m in conversations[c].messages.indices
            where conversations[c].messages[m].isStreaming && conversations[c].messages[m].runID == nil {
                conversations[c].messages[m].isStreaming = false
                conversations[c].messages[m].finishTools(cut: true)
                // Sans ce marqueur, une reponse vide s'affiche comme une bulle fantome.
                if conversations[c].messages[m].errorText == nil {
                    conversations[c].messages[m].errorText = ConversationStore.interruptedText
                }
            }
        }
        return (conversations.sorted { $0.updatedAt > $1.updatedAt }, false)
    }
}
