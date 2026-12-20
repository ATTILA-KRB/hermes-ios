import Foundation

/// Sujet de depart a renvoyer apres une creation reussie : `Renvoyer` n'appelle jamais `createGroup`.
@MainActor
final class TopicRetry: ObservableObject {
    static let failureMessage = "La salle est créée, mais le sujet n'a pas été envoyé."
    /// Le sujet n'est jamais persiste (donnee privee) : il vit uniquement dans cette instance.
    static let notKeptNotice = "Si tu quittes l’app, le sujet ne sera pas conservé."
    /// Valeur neutre pour une salle ouverte sans sujet en attente.
    static let none = TopicRetry()

    @Published private(set) var isPending = false
    @Published private(set) var isSending = false
    private var text = ""
    private var roomID = ""
    /// Identifiant fixe : un renvoi n'enregistre le message qu'une fois sur le Mac.
    private let clientEventID = "ios-\(UUID().uuidString.lowercased())"
    private var configuration: HermesConfiguration?
    private let client: HermesAPIClient

    init(client: HermesAPIClient = HermesAPIClient()) { self.client = client }

    func arm(text: String, roomID: String, configuration: HermesConfiguration) {
        self.text = text
        self.roomID = roomID
        self.configuration = configuration
        isPending = true
    }

    /// Envoie le sujet comme premier message. Vrai si envoye.
    @discardableResult
    func send() async -> Bool {
        guard let configuration, !isSending else { return false }
        isSending = true
        defer { isSending = false }
        do {
            try await client.sendGroupMessage(roomID: roomID, text: text, clientEventID: clientEventID,
                                              configuration: configuration)
            isPending = false
            return true
        } catch {
            isPending = true
            return false
        }
    }

    func resend() async { await send() }
}

/// Salle creee, a ouvrir apres la fermeture de la feuille.
struct OpenedGroup: Identifiable, Hashable {
    let room: GroupRoom
    let retry: TopicRetry
    var id: String { room.id }
    static func == (lhs: OpenedGroup, rhs: OpenedGroup) -> Bool { lhs.room == rhs.room && lhs.retry === rhs.retry }
    func hash(into hasher: inout Hasher) { hasher.combine(room) }
}

/// Feuille « Nouveau groupe » : saisie, creation idempotente, sujet de depart.
@MainActor
final class NewGroupViewModel: ObservableObject {
    @Published var name = "" {
        didSet { let cleaned = GroupInputRules.clean(name); if cleaned != name { name = cleaned } }
    }
    @Published var selected: Set<String> = []
    @Published var topic = ""
    @Published private(set) var isCreating = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var created: OpenedGroup?
    /// Monotone, attache a la feuille (pas a la cle) : vrai apres un echec d'issue incertaine, la salle existe
    /// peut-etre deja. Ne retombe que par une creation reussie ou `abandonPending()`. Jamais persiste.
    @Published private(set) var pendingUncertain = false
    static let closeConfirmationMessage = "La création a peut-être abouti. Vérifiez la liste avant de recommencer."

    /// Participants proposes : Bots de l'app + profils du Mac (proxy :8443) + noms saisis a la main.
    /// Un membre n'a pas besoin de cle d'API : seul l'hote du groupe (le gateway) en utilise une.
    @Published private(set) var bots: [Bot]
    /// Etat du chargement des profils du Mac ; en cas d'echec, la saisie libre reste le repli.
    @Published private(set) var isLoadingProfiles = false
    @Published private(set) var profilesUnavailable = false
    @Published var manualName = ""
    @Published private(set) var manualError: String?
    private let profilesProvider: () async throws -> [MgmtProfile]
    /// Genere une fois par ouverture de feuille ; change seulement si nom ou participants changent.
    private(set) var clientRequestID: String
    private var keySignature: String?
    /// Apres un 409 : la cle est « brulee » cote serveur, la tentative suivante en prend une nouvelle.
    private var regenerateKey = false
    private let privateProfilesProvider: () -> [String]
    private let client: HermesAPIClient
    private let directory: GroupDirectory
    private let configurationProvider: () throws -> HermesConfiguration

    init(bots: [Bot], client: HermesAPIClient = HermesAPIClient(), directory: GroupDirectory = .shared,
         profiles: @escaping () async throws -> [MgmtProfile] = NewGroupViewModel.managementProfiles,
         privateProfiles: @escaping () -> [String] = { GroupInputRules.privateProfiles() },
         configuration: @escaping () throws -> HermesConfiguration = { try AppSettings.configuration(profile: nil) }) {
        self.privateProfilesProvider = privateProfiles
        self.bots = GroupInputRules.selectable(bots, among: privateProfiles())
        self.profilesProvider = profiles
        self.client = client
        self.directory = directory
        self.configurationProvider = configuration
        clientRequestID = UUID().uuidString.lowercased()
    }

    /// Profils du Mac via `GET /api/profiles` (proxy de gestion) ; echoue si l'acces gestion est absent.
    static func managementProfiles() async throws -> [MgmtProfile] {
        guard let configuration = AppSettings.managementConfiguration() else { throw ManagementError.notConfigured }
        return try await HermesManagementClient().profiles(configuration)
    }

    /// Ajoute les profils du Mac aux candidats (sans doublon, sans profil prive, sans `default`).
    func loadProfiles() async {
        guard !isLoadingProfiles else { return }
        isLoadingProfiles = true
        defer { isLoadingProfiles = false }
        do {
            let known = Set(bots.map { $0.profile.lowercased() })
            let extra = try await profilesProvider()
                .filter { !known.contains($0.name.lowercased()) }
                .map { Bot(profile: $0.name, name: $0.displayName) }
            bots = (bots + GroupInputRules.selectable(extra, among: privateProfilesProvider())).sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            profilesUnavailable = false
        } catch {
            profilesUnavailable = true
        }
    }

    /// Repli : un nom de profil saisi a la main, valide comme un profil Hermes, ajoute et coche.
    func addManualMember() {
        manualError = nil
        guard let profile = Bot.normalizedProfile(manualName) else {
            manualError = "Nom de profil invalide."
            return
        }
        guard !GroupInputRules.isExcluded(profile, among: privateProfilesProvider()) else {
            manualError = "Ce profil ne peut pas rejoindre un groupe."
            return
        }
        if !bots.contains(where: { $0.profile.lowercased() == profile }) {
            bots.append(Bot(profile: profile, name: profile))
        }
        if selected.count < GroupInputRules.memberRange.upperBound { selected.insert(profile) }
        manualName = ""
    }

    var selectedProfiles: [String] { GroupInputRules.normalized(members: bots.map(\.profile).filter(selected.contains)) }
    var canCreate: Bool {
        !isCreating && GroupInputRules.isValid(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            && GroupInputRules.memberRange.contains(selectedProfiles.count)
    }

    /// Explique a VoiceOver pourquoi « Créer » est inactif ; vide quand le bouton est utilisable.
    var createHint: String {
        if isCreating { return "" }
        return canCreate ? "" : "Choisissez un nom et de 2 à 6 Bots."
    }

    /// « Fermer quand même » : l'utilisateur abandonne l'incertitude (rien n'est conserve).
    func abandonPending() { pendingUncertain = false }

    func toggle(_ profile: String) {
        if selected.contains(profile) { selected.remove(profile) } else { selected.insert(profile) }
    }

    private var signature: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines) + "\u{0}" + selectedProfiles.joined(separator: "\u{0}")
    }

    /// Cree le groupe puis envoie le sujet. Un double appui pendant la requete est ignore.
    func create() async {
        guard canCreate else { return }
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }

        if regenerateKey || (keySignature != nil && keySignature != signature) { regenerateKey = false; clientRequestID = UUID().uuidString.lowercased() }
        keySignature = signature

        let configuration: HermesConfiguration
        let result: GroupCreateResult
        do {
            configuration = try configurationProvider()
            result = try await client.createGroup(name: name, members: selectedProfiles,
                                                  clientRequestID: clientRequestID, configuration: configuration)
        } catch let error as GroupCreateError {
            if error == .conflict { regenerateKey = true }
            if error.isUncertain { pendingUncertain = true }
            errorMessage = error.errorDescription
            return
        } catch {
            errorMessage = GroupCreateError.network.errorDescription
            return
        }

        pendingUncertain = false
        directory.add(result.room)
        let retry = TopicRetry(client: client)
        let text = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            retry.arm(text: text, roomID: result.room.roomID, configuration: configuration)
            await retry.send()
        }
        created = OpenedGroup(room: result.room, retry: retry)
    }
}
