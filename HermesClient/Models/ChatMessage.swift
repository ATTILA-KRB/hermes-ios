import Foundation

/// Etat d'une tache ou d'une etape d'outil.
enum TaskState: Equatable {
    case done, running, failed, interrupted
}

enum ChatRole: String, Codable, Equatable {
    case user
    case assistant
}

/// Une etape d'outil affichee sous la reponse de l'agent.
struct ToolActivity: Identifiable, Codable, Equatable {
    var id = UUID()
    var key: String?
    var tool: String
    var status: String?
    var detail: String?
    var isFinished = false
    var isFailed = false
    /// Debut de l'etape et duree mesuree cote app (absents des anciennes sauvegardes).
    var startedAt: Date?
    var seconds: Double?
    /// Etape coupee avant sa fin (arret de la tache, app fermee) : son resultat est inconnu.
    var wasCut: Bool?
    /// Arguments et resultat de l'appel, lus dans l'historique du Mac (absents des anciennes sauvegardes
    /// et du suivi en direct, qui ne donne qu'un resume).
    var arguments: String?
    var result: String?

    private static let finishedStatuses: Set<String> = ["completed", "complete", "done", "finished", "success", "succeeded", "end", "ended"]
    private static let failedStatuses: Set<String> = ["error", "failed", "failure"]

    mutating func apply(status newStatus: String?, at date: Date? = nil) {
        guard let newStatus else { return }
        status = newStatus
        let normalized = newStatus.lowercased()
        if Self.failedStatuses.contains(normalized) {
            isFailed = true
            finish(at: date)
        } else if Self.finishedStatuses.contains(normalized) {
            finish(at: date)
        }
    }

    /// Termine l'etape. La duree n'est mesuree que si l'instant de fin est connu :
    /// une etape close au rechargement de l'app n'a pas de duree fiable.
    mutating func finish(at date: Date?) {
        if !isFinished, seconds == nil, let date, let startedAt {
            seconds = max(0, date.timeIntervalSince(startedAt))
        }
        isFinished = true
    }

    var state: TaskState {
        if isFailed { return .failed }
        if wasCut == true { return .interrupted }
        return isFinished ? .done : .running
    }
}

struct ChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    let role: ChatRole
    var text: String
    /// Pieces jointes de la demande (metadonnees seulement ; absent des anciennes sauvegardes).
    var attachments: [ChatAttachment]?
    var tools: [ToolActivity] = []
    var isStreaming = false
    var errorText: String?
    /// Reponse de l'agent : modele demande, debut de l'envoi, duree, arret volontaire.
    var model: String?
    var startedAt: Date?
    var seconds: Double?
    var wasStopped: Bool?
    /// Execution cote serveur (`/v1/runs`) : elle continue sur le Mac quand l'app est en
    /// arriere-plan, et l'app la reprend a partir du dernier evenement recu.
    var runID: String?
    var lastSeq: Int?
    /// Demande de l'agent qui attend l'utilisateur (approbation ou question) ; absente des anciennes sauvegardes.
    var pendingControl: PendingControl?
    /// Decisions deja prises, dans l'ordre (resume affiche sous la reponse).
    var controlLog: [ControlRecord]?
    /// Consignes envoyees pendant l'execution.
    var steers: [String]?

    /// L'execution est suspendue en attendant une decision de l'utilisateur.
    var isAwaitingDecision: Bool { isStreaming && pendingControl != nil }

    /// Reponse attendue d'une execution que l'app peut reprendre.
    var isResumable: Bool { isStreaming && runID != nil }

    /// Etat d'une reponse de l'agent, lu d'un coup d'oeil dans l'en-tete de fiche.
    var state: TaskState {
        if isStreaming { return .running }
        if wasStopped == true || errorText == ConversationStore.interruptedText { return .interrupted }
        return errorText == nil ? .done : .failed
    }

    /// Un message est renvoye dans l'historique seulement s'il a du contenu valide.
    var isSendableHistory: Bool {
        errorText == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Applique un evenement de progression d'outil (mise a jour ou nouvelle etape).
    mutating func applyToolProgress(_ progress: ToolProgress, at date: Date = Date()) {
        let name = progress.tool ?? "Outil"

        if let key = progress.id, let index = tools.firstIndex(where: { $0.key == key }) {
            tools[index].apply(status: progress.status, at: date)
            if let detail = progress.message { tools[index].detail = detail }
            return
        }

        // Un evenement sans id mais avec un statut de fin concerne l'etape en cours du meme outil.
        if progress.id == nil, progress.status != nil,
           let index = tools.lastIndex(where: { $0.tool == name && !$0.isFinished }) {
            tools[index].apply(status: progress.status, at: date)
            if let detail = progress.message { tools[index].detail = detail }
            return
        }

        // Nouvelle etape : les precedentes sont considerees terminees.
        for index in tools.indices where !tools[index].isFinished {
            tools[index].finish(at: date)
        }
        var activity = ToolActivity(key: progress.id, tool: name, detail: progress.message, startedAt: date)
        activity.apply(status: progress.status, at: date)
        tools.append(activity)
    }

    /// `date` a nil : fin constatee apres coup (rechargement), sans mesure de duree.
    /// `cut` : la tache a ete coupee, les etapes encore en cours ne sont pas « terminees ».
    mutating func finishTools(at date: Date? = nil, cut: Bool = false) {
        for index in tools.indices {
            if cut, !tools[index].isFinished { tools[index].wasCut = true }
            tools[index].finish(at: date)
        }
    }
}
