import Foundation
import UIKit

/// Parametres d'un `POST /v1/runs` (injectables pour les tests).
struct RunStartRequest {
    var input: String
    var history: [ChatMessagePayload]
    var instructions: String?
    var idempotencyKey: String
    var sessionID: String?
    var cwd: String?
    var imageDataURLs: [String]
    var configuration: HermesConfiguration
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published var draft = ""
    /// Pieces jointes de la prochaine demande (octets en memoire jusqu'a l'envoi).
    @Published private(set) var attachments: [PendingAttachment] = []
    @Published var attachmentError: String?
    @Published private(set) var isSending = false
    /// Conversation affichee ; elle n'est sauvegardee qu'apres le premier message.
    @Published private(set) var conversationID = UUID()
    /// Projet de la conversation affichee (ou de la prochaine, tant qu'elle est vide).
    @Published private(set) var projectID: UUID?
    /// Origine sur le Mac de la conversation affichee (nil si creee dans l'app).
    @Published private(set) var source: String?
    /// Bot de la conversation affichee (nil : principal) ; tous ses appels partent vers lui.
    @Published private(set) var profile: String?
    /// Fil d'une conversation du Mac en cours de chargement, ou echec de ce chargement.
    @Published private(set) var isLoadingTranscript = false
    @Published private(set) var transcriptError: String?
    /// Session du Mac de la conversation affichee : chaque message y est envoye (`session_id`).
    private var sessionID: String?
    private var transcriptTask: Task<Void, Never>?

    private let client: HermesAPIClient
    private let store: ConversationStore
    private var followTask: Task<Void, Never>?
    /// Message dont l'app suit l'execution en ce moment.
    private(set) var followedMessageID: UUID?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private let management: HermesManagementClient
    private let managementConfiguration: () -> ManagementConfiguration?
    private let configurationProvider: (String?) throws -> HermesConfiguration
    private let starter: (RunStartRequest) async throws -> String
    private let capabilitiesProvider: (String?) -> ServerCapabilities?

    /// Reponses a une demande de l'agent en cours d'envoi, et refus lisibles, par message.
    @Published private(set) var controlBusy: Set<UUID> = []
    @Published private(set) var controlErrors: [UUID: String] = [:]
    /// Echec de la derniere consigne (jamais sauvegarde).
    @Published private(set) var steerError: String?

    /// Probleme de suivi non fatal (cle refusee) : l'execution continue sur le Mac, la reponse
    /// reste reprenable. Jamais sauvegarde.
    @Published private(set) var followIssue: String?
    /// Une demande d'arret est en cours d'envoi au Mac.
    @Published private(set) var isStopping = false
    /// L'arret n'a pas pu etre transmis au Mac : il est rejoue au retour au premier plan.
    @Published private(set) var stopError: String?
    /// Pieces jointes preparees par message utilisateur (memoire seulement) : `retry()` les renvoie.
    private var preparedAttachments: [UUID: [PendingAttachment]] = [:]
    /// Demarrages de run en cours, par reponse : ils survivent a un changement de conversation
    /// (le run peut etre cree sur le Mac apres coup) et ne sont annules que par un Stop.
    private var startTasks: [UUID: Task<String, Error>] = [:]
    /// Reponses arretees par l'utilisateur avant que le Mac ait renvoye l'identifiant du run.
    private var userStopped: Set<UUID> = []

    static let attachmentsGoneText = "Les pièces jointes de cette demande ne sont plus disponibles : ajoute-les de nouveau avant de réessayer."
    static let stopFailedText = "L’arrêt n’a pas pu être transmis au Mac. Il sera retenté au retour au premier plan."

    init(store: ConversationStore, client: HermesAPIClient = HermesAPIClient(),
         management: HermesManagementClient = HermesManagementClient(),
         managementConfiguration: @escaping () -> ManagementConfiguration? = { AppSettings.managementConfiguration() },
         configuration: @escaping (String?) throws -> HermesConfiguration = { try AppSettings.configuration(profile: $0) },
         starter: ((RunStartRequest) async throws -> String)? = nil,
         capabilities: @escaping (String?) -> ServerCapabilities? = { ServerCapabilitiesCache().load(profile: $0) }) {
        self.capabilitiesProvider = capabilities
        self.store = store
        self.client = client
        self.management = management
        self.managementConfiguration = managementConfiguration
        self.configurationProvider = configuration
        self.starter = starter ?? { request in
            try await client.startRun(
                input: request.input, history: request.history, instructions: request.instructions,
                idempotencyKey: request.idempotencyKey, sessionID: request.sessionID, cwd: request.cwd,
                imageDataURLs: request.imageDataURLs, configuration: request.configuration)
        }
    }

    var canSend: Bool {
        !isSending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    // MARK: - Pieces jointes

    func addImage(_ data: Data, filename: String = "image.jpg") {
        add { try AttachmentPreparer.prepareImage(data, filename: filename) }
    }

    /// Variante de l'ecran : redimensionnement et encodage JPEG hors du thread principal.
    func addImageAsync(_ data: Data, filename: String = "image.jpg") async {
        do {
            let prepared = try await AttachmentPreparer.prepareImageAsync(data, filename: filename)
            add { prepared }
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    /// Fichier texte joint en ligne dans le message (aucun jeton de gestion requis).
    func addFile(_ data: Data, filename: String, mimeType: String? = nil) {
        add { try AttachmentPreparer.prepareFile(data, filename: filename, mimeType: mimeType) }
    }

    private func add(_ prepare: () throws -> PendingAttachment) {
        guard attachments.count < AttachmentPreparer.maxCount else {
            attachmentError = AttachmentError.tooMany.errorDescription
            return
        }
        do {
            attachments.append(try prepare())
            attachmentError = nil
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    func removeAttachment(_ id: UUID) { attachments.removeAll { $0.id == id } }

    var project: Project? { store.project(id: projectID) }

    func send() {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty, !isSending else { return }
        if text.isEmpty { text = "Regarde la pièce jointe." }
        // Fichiers texte joints en ligne ; le message complet doit tenir dans ce que le serveur conserve.
        let runText = AttachmentPreparer.text(text, files: attachments.filter { $0.kind == .file })
        guard runText.count <= AttachmentPreparer.maxMessageCharacters else {
            attachmentError = AttachmentError.messageTooLong.errorDescription
            return
        }
        let imageDataURLs = attachments.filter { $0.kind == .image }.map(AttachmentPreparer.dataURL)

        let configuration: HermesConfiguration
        do {
            configuration = try configurationProvider(profile)
        } catch {
            // On garde le brouillon pour que l'utilisateur ne perde pas son message.
            messages.append(ChatMessage(role: .assistant, text: "", errorText: HermesError.describe(error)))
            return
        }

        // Avec une session, le Mac recharge l'historique. Sans session (conversations d'avant la
        // synchro), l'historique est renvoye : le Mac ne le conserve pas d'un run a l'autre.
        let targetSession = sessionID
        let history = targetSession != nil ? [] : messages
            .filter(\.isSendableHistory)
            .map { ChatMessagePayload(role: $0.role.rawValue, content: $0.text) }
        // Premiere demande : son run devient la session de la conversation.
        let opensSession = targetSession == nil && history.isEmpty
        // Les projets sont des dossiers du bot principal : jamais envoyes a un autre bot.
        let instructions = profile == nil ? project?.instructions : nil
        let projectFolder = profile == nil ? project?.folder : nil
        transcriptTask?.cancel()
        transcriptTask = nil
        isLoadingTranscript = false

        draft = ""
        let pending = attachments
        attachments = []
        attachmentError = nil
        var userMessage = ChatMessage(role: .user, text: text)
        if !pending.isEmpty {
            userMessage.attachments = pending.map(\.info)
            preparedAttachments[userMessage.id] = pending
        }
        messages.append(userMessage)
        let assistant = ChatMessage(role: .assistant, text: "", isStreaming: true,
                                    model: configuration.model, startedAt: Date())
        let assistantID = assistant.id
        messages.append(assistant)
        isSending = true
        followedMessageID = assistantID
        followIssue = nil
        stopError = nil
        persist()
        RunNotifier.requestAuthorizationIfNeeded()

        let starter = self.starter
        let start = Task { () -> String in
            try await starter(RunStartRequest(
                input: runText, history: history, instructions: instructions,
                idempotencyKey: assistantID.uuidString, sessionID: targetSession, cwd: projectFolder,
                imageDataURLs: imageDataURLs, configuration: configuration))
        }
        startTasks[assistantID] = start
        let conversationID = self.conversationID
        followTask = Task { [weak self] in
            let result = await start.result
            await self?.startFinished(result, assistantID: assistantID, conversationID: conversationID,
                                      opensSession: opensSession, configuration: configuration)
        }
    }

    /// Reponse du Mac a `POST /v1/runs` (ou echec). Le run existe sur le Mac des cet instant : son
    /// identifiant est enregistre meme si la tache de suivi a ete annulee entre-temps.
    private func startFinished(_ result: Result<String, Error>, assistantID: UUID, conversationID: UUID,
                               opensSession: Bool, configuration: HermesConfiguration) async {
        startTasks[assistantID] = nil
        let stopRequested = userStopped.remove(assistantID) != nil
        let runID: String
        switch result {
        case let .failure(error):
            if messages.contains(where: { $0.id == assistantID }), self.conversationID == conversationID {
                fail(assistantID, error: error)
            } else {
                failStored(conversationID: conversationID, messageID: assistantID, error: error)
            }
            return
        case let .success(id):
            runID = id
        }
        let displayed = self.conversationID == conversationID && messages.contains { $0.id == assistantID }
        if displayed {
            update(assistantID) { Self.attachRunID(runID, to: &$0, userStopped: stopRequested) }
            if opensSession, sessionID == nil { sessionID = runID }
            persist()
        } else {
            recordRunIDInStore(runID, conversationID: conversationID, messageID: assistantID,
                               opensSession: opensSession, userStopped: stopRequested)
        }
        if stopRequested {
            // Stop demande pendant l'envoi : le run existe, il faut l'arreter sur le Mac.
            _ = await sendStop(runID: runID, configuration: configuration)
            return
        }
        guard displayed else { return }
        if Task.isCancelled {
            // Suivi suspendu : la reponse reste reprenable (retour au premier plan, RunMonitor).
            if followTask == nil { resume() }
            return
        }
        await follow(assistantID, configuration: configuration)
    }

    /// Enregistre l'identifiant du run sur la reponse. Une reponse figee « arretee » par un simple
    /// changement de conversation (pas par un Stop) redevient reprenable.
    private static func attachRunID(_ runID: String, to message: inout ChatMessage, userStopped: Bool) {
        message.runID = runID
        if !userStopped, !message.isStreaming, message.wasStopped == true, message.errorText == nil {
            message.isStreaming = true
            message.wasStopped = nil
            message.seconds = nil
        }
    }

    private func recordRunIDInStore(_ runID: String, conversationID: UUID, messageID: UUID,
                                    opensSession: Bool, userStopped: Bool) {
        guard var conversation = store.conversation(id: conversationID),
              let index = conversation.messages.firstIndex(where: { $0.id == messageID })
        else { return }
        Self.attachRunID(runID, to: &conversation.messages[index], userStopped: userStopped)
        if opensSession, conversation.sessionID == nil { conversation.sessionID = runID }
        store.upsert(conversation)
    }

    private func failStored(conversationID: UUID, messageID: UUID, error: Error) {
        guard var conversation = store.conversation(id: conversationID),
              let index = conversation.messages.firstIndex(where: { $0.id == messageID }),
              conversation.messages[index].isStreaming
        else { return }
        let cancelled = Self.isCancellation(error)
        conversation.messages[index].isStreaming = false
        conversation.messages[index].pendingControl = nil
        conversation.messages[index].finishTools(at: Date(), cut: cancelled)
        if cancelled { conversation.messages[index].wasStopped = true } else {
            conversation.messages[index].errorText = HermesError.describe(error)
        }
        store.upsert(conversation)
    }

    /// Arrete la tache : sur le Mac d'abord, puis dans l'app. Si le Mac n'a pas recu l'ordre, la
    /// reponse n'est PAS affichee « arretee » : elle continue, et l'arret est rejoue plus tard.
    func stop() {
        guard let id = followedMessageID ?? messages.last(where: \.isStreaming)?.id,
              let index = messages.firstIndex(where: { $0.id == id })
        else { return }
        guard let runID = messages[index].runID else {
            // Run en cours de creation : l'arret sera transmis des que le Mac renverra son identifiant.
            userStopped.insert(id)
            startTasks[id]?.cancel()
            endFollowing()
            close(index, stopped: true)
            persist()
            return
        }
        guard !isStopping else { return }
        isStopping = true
        stopError = nil
        let conversationID = self.conversationID
        let configuration = try? configurationProvider(profile)
        Task { [weak self] in
            guard let self else { return }
            let sent: Bool
            if let configuration {
                sent = await self.sendStop(runID: runID, configuration: configuration)
            } else {
                sent = false
                self.stopError = Self.stopFailedText
            }
            self.isStopping = false
            guard sent else { return }
            if self.conversationID == conversationID, let index = self.messages.firstIndex(where: { $0.id == id }) {
                if self.messages[index].isStreaming {
                    self.endFollowing()
                    self.close(index, stopped: true)
                    self.persist()
                }
            } else {
                self.store.settle(conversationID: conversationID, messageID: id,
                                  outcome: RunOutcome(status: "cancelled"))
            }
        }
    }

    /// Envoie l'ordre d'arret ; en cas d'echec, le garde pour le rejouer (`RunMonitor`).
    private func sendStop(runID: String, configuration: HermesConfiguration) async -> Bool {
        do {
            try await client.stopRun(runID: runID, configuration: configuration)
            return true
        } catch {
            RunMonitor.addPendingStop(runID: runID, profile: configuration.profile)
            stopError = Self.stopFailedText
            return false
        }
    }

    /// Relance la derniere demande quand sa reponse a echoue ou a ete interrompue.
    var canRetry: Bool {
        guard !isSending, let last = messages.last, last.role == .assistant else { return false }
        return last.state == .failed || last.state == .interrupted
    }

    func retry() {
        guard canRetry, let userIndex = messages.lastIndex(where: { $0.role == .user }) else { return }
        let user = messages[userIndex]
        var restored: [PendingAttachment] = []
        if let infos = user.attachments, !infos.isEmpty {
            restored = preparedAttachments[user.id] ?? []
            // Pieces jointes perdues (app relancee) : on le dit, on n'envoie pas sans.
            guard restored.count == infos.count else {
                attachmentError = Self.attachmentsGoneText
                return
            }
        }
        messages.removeSubrange(userIndex...)
        preparedAttachments[user.id] = nil
        attachments = restored
        attachmentError = nil
        draft = user.text
        send()
    }

    /// Numero de la tache affichee (celui qu'elle recevra si elle n'est pas encore enregistree).
    var taskNumber: Int {
        store.conversation(id: conversationID)?.number ?? store.nextNumber
    }

    // MARK: - Cycle de vie

    /// Sauvegarde la reponse partielle (app inactive) : iOS peut tuer l'app ensuite.
    func saveProgress() {
        guard isSending else { return }
        persist()
    }

    /// Passage en arriere-plan : sauvegarde, puis iOS laisse quelques dizaines de secondes
    /// pour suivre la reponse. L'execution, elle, continue sur le Mac.
    func enterBackground() {
        persist()
        guard followTask != nil, backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "hermes.run") { [weak self] in
            Task { @MainActor in self?.suspendFollowing() }
        }
    }

    /// Retour au premier plan (ou reouverture) : reprend une execution non terminee.
    func resume() {
        endBackgroundTask()
        guard followTask == nil else { return }
        // Une actualisation en arriere-plan a pu figer la reponse dans le magasin.
        if let stored = store.conversation(id: conversationID), stored.messages != messages {
            messages = stored.messages
        }
        guard let message = messages.last(where: \.isResumable),
              let configuration = try? configurationProvider(profile)
        else { return }
        let id = message.id
        isSending = true
        followedMessageID = id
        followIssue = nil
        // Arrets non transmis plus tot : rejoues des que l'app revient au premier plan.
        let client = self.client
        Task { await RunMonitor.replayPendingStops(client: client) }
        followTask = Task { [weak self] in
            await self?.follow(id, configuration: configuration)
        }
    }

    /// Nouvelle tache. `bot` : profil vise ; par defaut, le bot filtre dans la liste.
    func newConversation(in projectID: UUID? = nil, bot: String?? = nil) {
        detachCurrent()
        conversationID = UUID()
        messages = []
        sessionID = nil
        source = nil
        profile = bot ?? BotFilter(storage: UserDefaults.standard.string(forKey: AppSettings.botFilterKey) ?? "")
            .newTaskProfile
        self.projectID = profile == nil ? projectID : nil
    }

    func open(_ conversation: Conversation) {
        guard conversation.id != conversationID else {
            refreshTranscriptIfNeeded()
            return
        }
        detachCurrent()
        conversationID = conversation.id
        messages = conversation.messages
        projectID = conversation.projectID
        sessionID = conversation.sessionID
        source = conversation.source
        profile = conversation.profile
        resume()
        refreshTranscriptIfNeeded()
    }

    // MARK: - Conversations du Mac

    /// Recharge le fil d'une conversation du Mac s'il a change depuis le dernier import
    /// (a l'ouverture, ou apres une synchro qui l'a marque). Jamais pendant une reponse.
    func refreshTranscriptIfNeeded() {
        guard let stored = store.conversation(id: conversationID), stored.isFromMac,
              let sessionID = stored.sessionID,
              stored.needsReload != false || messages.isEmpty,
              !isSending, !messages.contains(where: \.isStreaming), transcriptTask == nil,
              let configuration = try? configurationProvider(stored.profile)
        else { return }
        let id = conversationID
        let model = stored.model
        let client = self.client
        isLoadingTranscript = true
        transcriptError = nil
        transcriptTask = Task { [weak self] in
            do {
                let transcript = try await client.sessionTranscript(id: sessionID, model: model,
                                                                    configuration: configuration)
                guard let self, !Task.isCancelled else { return }
                self.finishTranscript()
                guard self.conversationID == id, !self.isSending else { return }
                self.store.replaceTranscript(conversationID: id, messages: transcript)
                self.messages = transcript
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.finishTranscript()
                if self.conversationID == id { self.transcriptError = HermesError.describe(error) }
            }
        }
    }

    private func finishTranscript() {
        transcriptTask = nil
        isLoadingTranscript = false
    }

    /// Range la conversation affichee dans un projet.
    func setProject(_ id: UUID?) {
        projectID = id
        if store.conversation(id: conversationID) != nil {
            store.move(conversationID: conversationID, to: id)
        }
    }

    /// A appeler apres une suppression dans l'historique.
    func conversationsDeleted(_ ids: Set<UUID>) {
        guard ids.contains(conversationID) else { return }
        endFollowing()
        conversationID = UUID()
        messages = []
        sessionID = nil
        source = nil
        profile = nil
    }

    /// Change le bot d'une tache pas encore commencee (les suivantes restent chez leur bot).
    func setBot(_ bot: String?) {
        guard messages.isEmpty, store.conversation(id: conversationID) == nil else { return }
        profile = bot
        if bot != nil { projectID = nil }
    }

    /// A appeler apres la suppression d'un projet.
    func projectDeleted(_ id: UUID) {
        if projectID == id { projectID = nil }
    }

    // MARK: - Controle du run (approbations, questions, consignes)

    /// Le champ de saisie peut envoyer une consigne : reponse en cours sur le Mac, fonction annoncee par le serveur.
    var canSteer: Bool {
        guard isSending, capabilitiesProvider(profile)?.runSteer == true,
              let id = followedMessageID,
              messages.first(where: { $0.id == id })?.runID != nil
        else { return false }
        return true
    }

    /// Reponse a une demande d'approbation (`once`, `session`, `always`, `deny`).
    func respondToApproval(messageID: UUID, choice: String) {
        guard let message = messages.first(where: { $0.id == messageID }),
              let runID = message.runID, let control = message.pendingControl, control.kind == .approval,
              !controlBusy.contains(messageID)
        else { return }
        sendControl(messageID: messageID, control: control, record: ControlSummary.approval(choice)) { client, configuration in
            try await client.respondToApproval(runID: runID, choice: choice, requestID: control.requestID,
                                               generation: control.generation, configuration: configuration)
        }
    }

    /// Reponse a une question de l'agent (texte libre ou l'un des choix proposes).
    func answerClarification(messageID: UUID, answer: String) {
        guard let message = messages.first(where: { $0.id == messageID }),
              let runID = message.runID, let control = message.pendingControl, control.kind == .clarify,
              !controlBusy.contains(messageID)
        else { return }
        sendControl(messageID: messageID, control: control, record: ControlSummary.answer(answer)) { client, configuration in
            try await client.answerClarification(runID: runID, answer: answer, requestID: control.requestID,
                                                 generation: control.generation, configuration: configuration)
        }
    }

    private func sendControl(messageID: UUID, control: PendingControl, record: ControlRecord,
                             _ call: @escaping (HermesAPIClient, HermesConfiguration) async throws -> Void) {
        let configuration: HermesConfiguration
        do { configuration = try configurationProvider(profile) } catch {
            controlErrors[messageID] = HermesError.describe(error)
            return
        }
        controlBusy.insert(messageID)
        controlErrors[messageID] = nil
        let client = self.client
        Task { [weak self] in
            do {
                try await call(client, configuration)
                guard let self else { return }
                self.controlBusy.remove(messageID)
                self.update(messageID) { $0.resolveControl(record, requestID: control.requestID) }
                self.persist()
            } catch {
                guard let self else { return }
                self.controlBusy.remove(messageID)
                if let refusal = error as? RunControlError, refusal.isSettled {
                    // Deja traitee ou run termine : l'encart se fige au lieu de rester cliquable.
                    self.controlErrors[messageID] = refusal.errorDescription
                    self.update(messageID) { $0.resolveControl(ControlSummary.handledElsewhere, requestID: control.requestID) }
                    self.persist()
                } else {
                    self.controlErrors[messageID] = HermesError.describe(error)
                }
            }
        }
    }

    /// Envoie le brouillon comme consigne au run en cours.
    func sendSteer() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSteer, !text.isEmpty, let id = followedMessageID,
              let runID = messages.first(where: { $0.id == id })?.runID,
              let configuration = try? configurationProvider(profile)
        else { return }
        steerError = nil
        let client = self.client
        Task { [weak self] in
            do {
                try await client.steerRun(runID: runID, text: text, configuration: configuration)
                guard let self else { return }
                if self.draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { self.draft = "" }
                self.update(id) { $0.steers = ($0.steers ?? []) + [text] }
                self.persist()
            } catch {
                // Le brouillon est conserve : rien n'est perdu.
                self?.steerError = (error as? RunControlError)?.errorDescription ?? HermesError.describe(error)
            }
        }
    }

    // MARK: - Suivi d'une execution

    /// Suit le flux d'evenements jusqu'a la fin de l'execution, en se reconnectant au besoin.
    private func follow(_ id: UUID, configuration: HermesConfiguration) async {
        var failures = 0
        while !Task.isCancelled {
            guard let message = messages.first(where: { $0.id == id }), message.isStreaming,
                  let runID = message.runID
            else { break }
            do {
                for try await (seq, event, date) in client.runEvents(runID: runID, after: message.lastSeq,
                                                               configuration: configuration) {
                    failures = 0
                    apply(event, seq: seq, date: date, to: id)
                    if case .finished = event { break }
                }
                if Task.isCancelled { return }
                // Flux ferme sans evenement de fin (coupure, flux tronque) : on lit le statut.
                if try await checkStatus(id, runID: runID, configuration: configuration) { break }
            } catch is RunStreamGone {
                // Le Mac n'a plus le flux : on interroge le statut jusqu'a la fin.
                do {
                    if try await checkStatus(id, runID: runID, configuration: configuration) { break }
                } catch {
                    if Self.isCancellation(error) { return }
                    if case HermesError.unauthorized = error { return suspendOnUnauthorized(error) }
                    failures += 1
                }
                try? await Task.sleep(for: .seconds(3))
                continue
            } catch {
                if Task.isCancelled || Self.isCancellation(error) { return }
                if case HermesError.unauthorized = error { return suspendOnUnauthorized(error) }
                failures += 1
            }
            // Reseau instable : nouvelle tentative, de plus en plus espacee.
            try? await Task.sleep(for: .seconds(min(15, 1 << min(failures, 4))))
        }
        if !Task.isCancelled, followedMessageID == id { didFinish(id) }
    }

    /// Lit le statut ; renvoie true si l'execution est finie (reponse figee).
    private func checkStatus(_ id: UUID, runID: String, configuration: HermesConfiguration) async throws -> Bool {
        guard messages.first(where: { $0.id == id })?.isStreaming == true else { return true }
        // Fin constatee apres coup : pas de duree mesuree.
        guard let outcome = try await client.runStatus(runID: runID, configuration: configuration) else {
            update(id) { $0.settle(RunOutcome(status: "failed", error: ChatMessage.runLostText), at: nil) }
            return true
        }
        guard outcome.isTerminal else {
            // Run en attente d'une decision (flux perdu) : l'encart reapparait.
            update(id) { $0.applyLiveStatus(outcome) }
            persist()
            return false
        }
        update(id) { $0.settle(outcome, at: nil) }
        return true
    }

    private func apply(_ event: RunEvent, seq: Int?, date: Date?, to id: UUID) {
        // Horloge du Mac, bornee a maintenant (horloges legerement decalees).
        let at = min(date ?? Date(), Date())
        update(id) { $0.apply(event, seq: seq, at: at) }
        // Un point de reprise sauvegarde a chaque etape : iOS peut tuer l'app a tout moment.
        switch event {
        case .tool:
            persist()
        case .controlRequest:
            persist()
            // L'app n'est plus a l'ecran : l'utilisateur doit savoir que le Mac attend.
            if UIApplication.shared.applicationState != .active,
               let conversation = store.conversation(id: conversationID),
               let message = messages.first(where: { $0.id == id }) {
                RunNotifier.notifyAwaitingDecision(conversation: conversation, message: message)
            }
        case .controlSettled:
            persist()
        default:
            break
        }
    }

    /// Fin normale du suivi : sauvegarde et notification si l'app n'est pas a l'ecran.
    private func didFinish(_ id: UUID) {
        endFollowing()
        persist()
        if UIApplication.shared.applicationState != .active,
           let conversation = store.conversation(id: conversationID),
           let message = conversation.messages.first(where: { $0.id == id }) {
            RunNotifier.notifyFinished(conversation: conversation, message: message)
        }
        endBackgroundTask()
    }

    /// Cle refusee en cours de suivi : le run continue sur le Mac, on ne fige PAS la reponse.
    /// Le suivi s'arrete, `runID` et `isStreaming` restent (reprise apres correction de la cle).
    private func suspendOnUnauthorized(_ error: Error) {
        followIssue = HermesError.describe(error)
        followTask = nil
        followedMessageID = nil
        isSending = false
        persist()
        RunMonitor.scheduleRefresh(store: store)
        endBackgroundTask()
    }

    private func fail(_ id: UUID, error: Error) {
        guard let index = messages.firstIndex(where: { $0.id == id }), messages[index].isStreaming else { return }
        if followedMessageID == id { endFollowing() }
        let cancelled = Self.isCancellation(error)
        close(index, stopped: cancelled)
        if !cancelled { messages[index].errorText = HermesError.describe(error) }
        persist()
        endBackgroundTask()
    }

    /// iOS reprend la main : on arrete de suivre, la reponse reste reprenable.
    private func suspendFollowing() {
        followTask?.cancel()
        followTask = nil
        followedMessageID = nil
        isSending = false
        persist()
        RunMonitor.scheduleRefresh(store: store)
        endBackgroundTask()
    }

    private func endFollowing() {
        followTask?.cancel()
        followTask = nil
        followedMessageID = nil
        isSending = false
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Private

    /// Quitte la conversation affichee. Une execution sur le Mac continue (reprise a la reouverture) ;
    /// une reponse sans execution distante est figee comme arretee.
    private func detachCurrent() {
        endFollowing()
        transcriptTask?.cancel()
        transcriptTask = nil
        isLoadingTranscript = false
        transcriptError = nil
        // Un run en cours de creation n'est pas fige : son identifiant arrivera apres coup.
        for index in messages.indices where messages[index].isStreaming && messages[index].runID == nil
            && startTasks[messages[index].id] == nil {
            close(index, stopped: true)
        }
        preparedAttachments = [:]
        followIssue = nil
        stopError = nil
        persist()
    }

    private func update(_ id: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    private func persist() {
        guard !messages.isEmpty else { return }
        var conversation = store.conversation(id: conversationID)
            ?? Conversation(id: conversationID, title: Conversation.untitled)
        conversation.messages = messages
        // Une conversation du Mac garde le titre que le Mac lui donne.
        if !conversation.isFromMac { conversation.title = Conversation.title(for: messages) }
        conversation.projectID = projectID
        conversation.sessionID = sessionID
        conversation.profile = profile
        store.upsert(conversation)
    }

    /// Fige une reponse : durees mesurees, arret volontaire note.
    private func close(_ index: Int, stopped: Bool) {
        let now = Date()
        messages[index].isStreaming = false
        messages[index].pendingControl = nil
        messages[index].finishTools(at: now, cut: stopped)
        if let startedAt = messages[index].startedAt {
            messages[index].seconds = now.timeIntervalSince(startedAt)
        }
        if stopped { messages[index].wasStopped = true }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }
}
