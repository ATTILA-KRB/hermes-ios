import SwiftUI

/// Etat d'un test de connexion, partage par les reglages et le premier lancement.
enum ConnectionState: Equatable {
    case idle
    case testing
    case connected(models: Int)
    case failed(String)
}

/// Ligne d'etat de la connexion : repere de forme, titre, explication.
struct ConnectionStatusRow: View {
    let state: ConnectionState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StatusChip(text: title, tone: tone, symbol: symbol)
            if let detail {
                if case .failed = state {
                    NoticeStrip(text: detail, tone: .danger)
                } else {
                    Text(detail).textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// Forme et couleur : le symbole dit l'etat, la teinte le confirme.
    private var tone: Tone {
        switch state {
        case .idle: .neutral
        case .testing: .brand
        case .connected: .ok
        case .failed: .danger
        }
    }

    private var symbol: String? {
        switch state {
        case .idle: nil
        case .testing: "arrow.triangle.2.circlepath"
        case .connected: "checkmark"
        case .failed: "xmark"
        }
    }

    private var title: String {
        switch state {
        case .idle: String(localized: "Connexion non testée")
        case .testing: String(localized: "Test en cours…")
        case .connected: String(localized: "Connecté")
        case .failed: String(localized: "Connexion impossible")
        }
    }

    private var detail: String? {
        switch state {
        case .idle, .testing: nil
        case let .connected(models): models == 1 ? "1 modèle disponible" : "\(models) modèles disponibles"
        case let .failed(message): message
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    /// Saisie locale : l'adresse n'est enregistree par `AppSettings.testAndSave` qu'apres un test
    /// reussi (une frappe partielle ne doit jamais partir vers le reseau avec la cle).
    @State private var baseURL = UserDefaults.standard.string(forKey: AppSettings.baseURLKey) ?? ""
    @AppStorage(AppSettings.modelKey) private var model = AppSettings.defaultModel
    @State private var apiKey = AppSettings.apiKey
    @State private var availableModels: [String] = []
    @State private var connection: ConnectionState = .idle
    @State private var saveError: String?
    @State private var mgmtToken = KeychainStore.read(account: AppSettings.mgmtTokenAccount) ?? ""
    @AppStorage(GroupInputRules.privateProfilesKey) private var privateProfiles = ""
    @State private var editingBot: BotEditTarget?
    @State private var pairing: PairingViewModel.Step?
    @ScaledMetric(relativeTo: .subheadline) private var monoSize = 14.0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ConnectionStatusRow(state: connection)
                        .cardRow()
                    Button {
                        pairing = .scanning
                    } label: {
                        Label("Appairer avec un Mac", systemImage: "qrcode.viewfinder")
                            .textRole(.ui).foregroundStyle(Theme.brandInk)
                    }
                    .cardRow()
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Adresse").textRole(.meta).foregroundStyle(Theme.inkTertiary)
                        TextField("https://mon-mac.tailnet.ts.net", text: $baseURL, axis: .vertical)
                            .font(.system(size: monoSize, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .cardRow()
                    if case .success? = IrohAddress.validate(baseURL.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        IrohDeviceIDRow().cardRow()
                    }
                    LabeledContent {
                        SecureField("Aucune", text: $apiKey)
                            .textRole(.ui)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } label: {
                        Text("Clé API").textRole(.ui).foregroundStyle(Theme.ink)
                    }
                    .cardRow()
                    Button {
                        Task { await testConnection() }
                    } label: {
                        Text("Tester la connexion").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primaryAction)
                    .disabled(connection == .testing)
                    .listRowBackground(Color.clear)
                } header: {
                    SectionLabel("Serveur")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Adresse HTTPS complète de ton Mac, sans port ni chemin (par exemple celle de `tailscale serve`), ou adresse iroh d’un Mac appairé.")
                        Text("La clé est gardée dans le trousseau après un test réussi.")
                        if let addressIssue {
                            NoticeStrip(text: addressIssue.message, tone: addressIssue.blocking ? .danger : .caution)
                        }
                        if let saveError {
                            NoticeStrip(text: saveError, tone: .danger)
                        }
                    }
                    .textRole(.meta)
                    .foregroundStyle(Theme.inkTertiary)
                }

                Section {
                    LabeledContent {
                        SecureField("hmc_…", text: $mgmtToken)
                            .textRole(.ui)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } label: {
                        Text("Jeton").textRole(.ui).foregroundStyle(Theme.ink)
                    }
                    .cardRow()
                } header: {
                    SectionLabel("Gestion du Mac")
                } footer: {
                    Text("Lecture seule (kanban, skills, bots) via l’accès de gestion du Mac. Appairer avec le Mac l’enregistre ; en HTTPS, génère-le sur le Mac (port 8443). Il est distinct de la clé API.")
                        .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }

                BotsSection(editing: $editingBot) { ConversationStore.shared.removeConversations(ofBot: $0) }

                Section {
                    LabeledContent {
                        TextField("profil1, profil2", text: $privateProfiles)
                            .textRole(.ui)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } label: {
                        Text("Profils privés").textRole(.ui).foregroundStyle(Theme.ink)
                    }
                    .cardRow()
                } header: {
                    SectionLabel("Groupes")
                } footer: {
                    Text("Jamais proposés comme participants d'un groupe. Le serveur les refuse aussi.")
                        .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }

                Section {
                    if availableModels.isEmpty {
                        TextField(AppSettings.defaultModel, text: $model)
                            .font(.system(size: monoSize, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .cardRow()
                    } else {
                        Picker(selection: $model) {
                            ForEach(pickerModels, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        } label: {
                            Text("Modèle").textRole(.ui).foregroundStyle(Theme.ink)
                        }
                        .cardRow()
                    }
                } header: {
                    SectionLabel("Modèle par défaut")
                }
                // Saisie libre ou raccourci : le couple fournisseur+modele du menu du chat ne vaut plus.
                .onChange(of: model) { UserDefaults.standard.removeObject(forKey: AppSettings.modelProviderKey) }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Hermes").textRole(.wordmark).foregroundStyle(Theme.ink)
                        Text("Version \(Self.versionText)").textRole(.meta).foregroundStyle(Theme.inkTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .cardRow()
                } header: {
                    SectionLabel("À propos")
                }
            }
            .stagePage()
            .tint(Theme.brandInk)
            .sheet(item: $editingBot) { target in
                BotEditView(target: target)
            }
            .sheet(item: $pairing) { start in
                PairingView(model: PairingViewModel(start: start, onPaired: reloadAfterPairing))
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        Task { if await commit() { dismiss() } }
                    }
                    .disabled(connection == .testing)
                }
            }
            .task {
                // Une valeur deja enregistree mais refusee n'est PAS testee ici : le message s'affiche
                // en pied de section, la connexion existante continue de fonctionner.
                if ServerAddressValidator.validate(baseURL).refusal == nil { await testConnection() }
            }
        }
    }

    /// Reprend les valeurs enregistrees par l'appairage dans les champs de saisie.
    private func reloadAfterPairing() {
        baseURL = UserDefaults.standard.string(forKey: AppSettings.baseURLKey) ?? ""
        apiKey = AppSettings.apiKey
        mgmtToken = KeychainStore.read(account: AppSettings.mgmtTokenAccount) ?? ""
        saveError = nil
        Task { await testConnection() }
    }

    /// Version et build de l'app, lues dans Info.plist.
    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private var pickerModels: [String] {
        availableModels.contains(model) ? availableModels : [model] + availableModels
    }

    /// Diagnostic de l'adresse saisie ou deja enregistree (message fixe, jamais la valeur). Vide = rien a dire.
    private var addressIssue: (message: String, blocking: Bool)? {
        guard !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch ServerAddressValidator.validate(baseURL) {
        case .ok: return nil
        case let .warning(_, warning): return (warning.message, false)
        case let .refused(reason): return ("Adresse non conforme : " + reason.message, true)
        }
    }

    /// Enregistre les reglages. L'adresse et la cle ne sont ecrites que par un test reussi
    /// (`testAndSave`) ; une cle videe volontairement est supprimee sans test.
    private func commit() async -> Bool {
        do {
            // Le jeton est valide AVANT toute ecriture : un format invalide n'ecrit rien (cle API comprise).
            let cleaned = ManagementTokenFormat.sanitized(mgmtToken)
            if !cleaned.isEmpty, !ManagementTokenFormat.isValid(cleaned),
               cleaned != KeychainStore.read(account: AppSettings.mgmtTokenAccount) {
                throw ManagementTokenError.invalidFormat
            }
            if AppSettings.connectionNeedsTest(baseURL: baseURL, apiKey: apiKey) {
                await testConnection()
                guard case .connected = connection else {
                    saveError = "L’adresse et la clé ne sont enregistrées qu’après un test réussi."
                    return false
                }
            } else if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !AppSettings.apiKey.isEmpty {
                try AppSettings.saveAPIKey("")
            }
            if cleaned != KeychainStore.read(account: AppSettings.mgmtTokenAccount) {
                try AppSettings.saveMgmtToken(cleaned)
            }
            saveError = nil
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    /// Teste avec la cle du champ SANS l'enregistrer d'abord : une saisie erronee ne doit pas
    /// ecraser la cle valide du Keychain. Elle n'est sauvegardee qu'apres un test reussi.
    private func testConnection() async {
        connection = .testing
        do {
            let models = try await AppSettings.testAndSave(baseURL: baseURL, apiKey: apiKey, model: model)
            availableModels = models
            if model.trimmingCharacters(in: .whitespaces).isEmpty, let first = models.first {
                model = first
            }
            saveError = nil
            connection = .connected(models: models.count)
        } catch {
            connection = .failed(HermesError.describe(error))
        }
    }
}

#Preview {
    SettingsView()
}
