import BackgroundTasks
import Foundation
import OSLog
import UserNotifications
import UIKit

/// Notifications locales : une tache terminee pendant que l'app n'est pas a l'ecran.
enum RunNotifier {
    private static let askedKey = "hermes.notificationsAsked"
    /// Publiee avec l'UUID de la tache quand l'utilisateur touche une notification.
    static let openTask = Notification.Name("hermes.openTask")

    /// Titre fixe : le texte de la commande n'apparait jamais sur l'ecran verrouille.
    static let awaitingDecisionTitle = "Hermes attend ta décision"
    static let awaitingDecisionBody = "Ouvre la tâche pour répondre."

    /// Demande l'autorisation une seule fois, au premier envoi.
    static func requestAuthorizationIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: askedKey) else { return }
        UserDefaults.standard.set(true, forKey: askedKey)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Une execution attend une approbation ou une reponse : notification sans aucun detail de la demande.
    static func awaitingDecisionContent(conversation: Conversation) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = awaitingDecisionTitle
        content.body = awaitingDecisionBody
        content.sound = .default
        content.threadIdentifier = conversation.id.uuidString
        content.userInfo = ["conversationID": conversation.id.uuidString]
        return content
    }

    static func notifyAwaitingDecision(conversation: Conversation, message: ChatMessage) {
        let content = awaitingDecisionContent(conversation: conversation)
        let request = UNNotificationRequest(identifier: "decision-\(message.id.uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func notifyFinished(conversation: Conversation, message: ChatMessage) {
        let content = UNMutableNotificationContent()
        let number = conversation.number.map(TaskFormat.number) ?? ""
        content.title = [number, conversation.title].filter { !$0.isEmpty }.joined(separator: " · ")
        switch message.state {
        case .done:
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            content.body = text.isEmpty ? "Tâche terminée." : String(text.prefix(180))
        case .failed:
            content.body = message.errorText ?? "La tâche a échoué."
        case .interrupted:
            content.body = "Tâche interrompue."
        case .running:
            return
        }
        content.sound = .default
        content.threadIdentifier = conversation.id.uuidString
        content.userInfo = ["conversationID": conversation.id.uuidString]
        let request = UNNotificationRequest(identifier: message.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

/// Ordre d'arret que le Mac n'a pas recu : rejoue plus tard.
struct PendingStop: Equatable {
    var runID: String
    var profile: String?
}

/// Reprend les executions lancees depuis l'app et terminees sur le Mac hors de sa vue :
/// au retour au premier plan et lors des actualisations en arriere-plan accordees par iOS.
@MainActor
enum RunMonitor {
    static let refreshID = "com.attilakrb.hermesclient.runs"
    private static let logger = Logger(subsystem: "com.attilakrb.hermesclient", category: "runs")
    /// Delai avant la prochaine actualisation de fond : court tant qu'un run est attendu.
    static let pendingRunInterval: TimeInterval = 60
    static let idleInterval: TimeInterval = 15 * 60

    /// Arrets a rejouer (memoire seulement : un run perdu au redemarrage est repris par son statut).
    private(set) static var pendingStops: [PendingStop] = []

    static func addPendingStop(runID: String, profile: String?) {
        let stop = PendingStop(runID: runID, profile: profile)
        if !pendingStops.contains(stop) { pendingStops.append(stop) }
    }

    static func resetPendingStops() { pendingStops = [] }

    /// Demandes deja signalees par une notification (memoire seulement) : une par demande, pas une par passage.
    private(set) static var notifiedDecisions: Set<String> = []

    static func resetNotifiedDecisions() { notifiedDecisions = [] }

    /// Rejoue les ordres d'arret non transmis ; ceux qui aboutissent sont retires.
    static func replayPendingStops(client: HermesAPIClient = HermesAPIClient(),
                                   configuration: (String?) throws -> HermesConfiguration = { try AppSettings.configuration(profile: $0) }) async {
        for stop in pendingStops {
            guard let config = try? configuration(stop.profile) else { continue }
            do {
                try await client.stopRun(runID: stop.runID, configuration: config)
                pendingStops.removeAll { $0 == stop }
            } catch {
                continue
            }
        }
    }

    /// Tache d'actualisation en arriere-plan.
    static func refreshInBackground() async {
        let store = ConversationStore.shared
        await replayPendingStops()
        await refresh(store: store)
        await SessionSync.refresh(store: store, minimumInterval: 60)
        scheduleRefresh(store: store)
        // iOS suspend l'app des le retour : l'ecriture en attente part maintenant.
        store.flush()
    }

    /// Fige les reponses dont l'execution est finie. `skipping` : message suivi en direct par l'ecran.
    /// L'echec d'une execution (bot sans cle, 401, reseau) n'empeche pas de traiter les suivantes.
    static func refresh(store: ConversationStore, skipping followed: UUID? = nil,
                        client: HermesAPIClient = HermesAPIClient(),
                        configuration: (String?) throws -> HermesConfiguration = { try AppSettings.configuration(profile: $0) },
                        isActive: () -> Bool = { UIApplication.shared.applicationState == .active },
                        notify: (Conversation, ChatMessage) -> Void = RunNotifier.notifyFinished,
                        notifyDecision: (Conversation, ChatMessage) -> Void = RunNotifier.notifyAwaitingDecision) async {
        let active = isActive()
        for run in store.pendingRuns where run.messageID != followed {
            // Chaque execution est suivie aupres de son bot.
            guard let config = try? configuration(run.profile) else { continue }
            let outcome: RunOutcome
            do {
                guard let status = try await client.runStatus(runID: run.runID, configuration: config) else {
                    outcome = RunOutcome(status: "failed", error: ChatMessage.runLostText)
                    store.settle(conversationID: run.conversationID, messageID: run.messageID, outcome: outcome)
                    continue
                }
                outcome = status
            } catch {
                // Mac injoignable, cle refusee : cette execution est reessayee plus tard, pas les autres.
                continue
            }
            guard outcome.isTerminal else {
                await recordPending(outcome, run: run, store: store, active: active, notifyDecision: notifyDecision)
                continue
            }
            store.settle(conversationID: run.conversationID, messageID: run.messageID, outcome: outcome)
            if !active, let conversation = store.conversation(id: run.conversationID),
               let message = conversation.messages.first(where: { $0.id == run.messageID }) {
                notify(conversation, message)
            }
        }
    }

    /// Run en attente d'une decision : l'encart est memorise sur la reponse (il apparait a l'ouverture de la
    /// tache) et, app hors ecran, une notification locale previent l'utilisateur, une fois par demande.
    private static func recordPending(_ outcome: RunOutcome,
                                      run: (conversationID: UUID, messageID: UUID, runID: String, profile: String?),
                                      store: ConversationStore, active: Bool,
                                      notifyDecision: (Conversation, ChatMessage) -> Void) async {
        guard var conversation = store.conversation(id: run.conversationID),
              let index = conversation.messages.firstIndex(where: { $0.id == run.messageID })
        else { return }
        let before = conversation.messages[index]
        conversation.messages[index].applyLiveStatus(outcome)
        if conversation.messages[index] != before { store.upsert(conversation) }
        guard let pending = conversation.messages[index].pendingControl, !active else { return }
        let key = run.runID + "/" + (pending.requestID ?? "-")
        guard notifiedDecisions.insert(key).inserted else { return }
        notifyDecision(conversation, conversation.messages[index])
    }

    /// Demande a iOS une actualisation en arriere-plan : toutes les minutes tant qu'une execution est
    /// attendue, sinon plus rarement pour garder la liste des taches a jour. Rien si l'app n'est pas configuree.
    static func scheduleRefresh(store: ConversationStore,
                                isConfigured: () -> Bool = { (try? AppSettings.configuration()) != nil },
                                submit: (BGAppRefreshTaskRequest) throws -> Void = { try BGTaskScheduler.shared.submit($0) },
                                onFailure: (Error) -> Void = RunMonitor.logSubmitFailure) {
        let hasPending = !store.pendingRuns.isEmpty
        guard hasPending || isConfigured() else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: hasPending ? pendingRunInterval : idleInterval)
        do {
            try submit(request)
        } catch {
            onFailure(error)
        }
    }

    /// Journal sans donnee sensible : domaine et code d'erreur suffisent.
    static func logSubmitFailure(_ error: Error) {
        let nsError = error as NSError
        logger.error("Planification de l'actualisation refusee : \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
    }
}
