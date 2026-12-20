import Foundation

/// Fil d'un groupe : chargement du journal, suivi par interrogation reguliere, envoi.
///
/// Le Mac est la reference : l'app relit le journal (`since_seq`) et n'y ecrit qu'en envoyant
/// des messages. Interrogation toutes les 3 s pendant qu'un bot repond, 10 s sinon.
@MainActor
final class GroupChatViewModel: ObservableObject {
    @Published private(set) var events: [GroupEvent] = []
    @Published private(set) var activity: GroupActivity = .idle
    @Published private(set) var isLoading = true
    @Published var errorMessage: String?
    @Published private(set) var isSending = false
    /// Message en cours d'envoi, affiche tout de suite.
    @Published private(set) var pending: String?

    let room: GroupRoom
    private let client: HermesAPIClient
    private var raw: [RawGroupEvent] = []
    private(set) var latestSeq = 0
    private var polling: Task<Void, Never>?

    private let configurationProvider: (String?) throws -> HermesConfiguration

    init(room: GroupRoom, client: HermesAPIClient = HermesAPIClient(),
         configurationProvider: @escaping (String?) throws -> HermesConfiguration = { try AppSettings.configuration(profile: $0) }) {
        self.room = room
        self.client = client
        self.configurationProvider = configurationProvider
    }

    private func configuration() throws -> HermesConfiguration {
        try configurationProvider(room.host)
    }

    func start() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let delay: UInt64 = self.activity.working || self.isSending ? 3 : 10
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
    }

    func refresh() async {
        do {
            let configuration = try configuration()
            // Rattrapage : un long historique arrive en plusieurs pages. Chaque page est fusionnee des
            // sa reception, et le curseur n'avance qu'apres la fusion : une page suivante en echec
            // ne fait perdre ni les evenements deja recus, ni ceux qu'il reste a relire.
            var received = 0
            while true {
                let page = try await client.groupLog(roomID: room.roomID, sinceSeq: latestSeq, configuration: configuration)
                merge(page.events)
                received += page.events.count
                let next = max(latestSeq, page.cursor, page.events.last?.seq ?? 0)
                let advanced = next > latestSeq
                latestSeq = next
                guard page.hasMore, advanced, received < 5_000 else { break }
            }
            activity = (try? await client.groupActivity(room: room, configuration: configuration)) ?? activity
            errorMessage = nil
        } catch {
            if raw.isEmpty || !(error is CancellationError) { errorMessage = HermesError.describe(error) }
        }
        isLoading = false
    }

    private func merge(_ fetched: [RawGroupEvent]) {
        guard !fetched.isEmpty else { return }
        let known = Set(raw.map(\.seq))
        raw += fetched.filter { !known.contains($0.seq) }
        raw.sort { $0.seq < $1.seq }
        events = GroupDecoder.thread(raw, members: room.members)
    }

    func send(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return false }
        isSending = true
        pending = text
        defer { isSending = false; pending = nil }
        let clientEventID = "ios-\(UUID().uuidString.lowercased())"
        do {
            let configuration = try configuration()
            // Un renvoi (reseau coupe) garde le meme identifiant : pas de doublon sur le Mac.
            do {
                try await client.sendGroupMessage(roomID: room.roomID, text: text, clientEventID: clientEventID,
                                                  configuration: configuration)
            } catch let error as URLError where error.code == .networkConnectionLost || error.code == .timedOut {
                try await client.sendGroupMessage(roomID: room.roomID, text: text, clientEventID: clientEventID,
                                                  configuration: configuration)
            }
            activity.working = true
            await refresh()
            return true
        } catch {
            errorMessage = HermesError.describe(error)
            return false
        }
    }

    func stopDiscussion() async {
        do {
            try await client.stopGroup(roomID: room.roomID, configuration: try configuration())
            await refresh()
        } catch {
            errorMessage = HermesError.describe(error)
        }
    }

    func continueDiscussion(_ discussionEventID: String) async {
        do {
            try await client.continueGroup(roomID: room.roomID, discussionEventID: discussionEventID,
                                           configuration: try configuration())
            activity.working = true
            await refresh()
        } catch {
            errorMessage = HermesError.describe(error)
        }
    }
}

/// Liste des groupes de tous les bots configures (principal compris).
@MainActor
final class GroupDirectory: ObservableObject {
    static let shared = GroupDirectory()

    @Published private(set) var rooms: [GroupRoom] = []
    private var lastLoad: Date?

    func load(minimumInterval: TimeInterval = 0, client: HermesAPIClient = HermesAPIClient()) async {
        if let lastLoad, Date().timeIntervalSince(lastLoad) < minimumInterval { return }
        let configurations = SessionSync.profiles().compactMap { try? AppSettings.configuration(profile: $0) }
        guard !configurations.isEmpty else { return }
        var results: [(host: String?, rooms: [GroupRoom]?)] = []
        // Un bot a la fois : une cle refusee ou un gateway sans le patch n'empeche pas les autres.
        for configuration in configurations {
            results.append((configuration.profile, try? await client.listGroups(configuration: configuration)))
        }
        guard results.contains(where: { $0.rooms != nil }) else { return }
        rooms = Self.merged(previous: rooms, results: results)
        lastLoad = Date()
    }

    /// Salles a afficher : celles qu'un hote vient de renvoyer, et, pour un hote injoignable
    /// (`rooms == nil`), celles deja connues, plutot que de les effacer sur une panne passagere.
    nonisolated static func merged(previous: [GroupRoom], results: [(host: String?, rooms: [GroupRoom]?)]) -> [GroupRoom] {
        var found: [GroupRoom] = []
        for result in results {
            if let rooms = result.rooms {
                found += rooms
            } else {
                found += previous.filter { $0.host == result.host }
            }
        }
        return found.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Ajoute une salle creee ici, ou remplace celle de meme identifiant : jamais de doublon.
    func add(_ room: GroupRoom) {
        if let index = rooms.firstIndex(where: { $0.id == room.id }) {
            rooms[index] = room
        } else {
            rooms.insert(room, at: 0)
        }
    }

    /// Groupes heberges par les bots du filtre.
    func rooms(matching filter: BotFilter) -> [GroupRoom] {
        switch filter {
        case .all: rooms
        case .principal: rooms.filter { $0.host == nil }
        case let .bot(profile): rooms.filter { $0.host == profile }
        }
    }
}
