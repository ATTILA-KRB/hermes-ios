import Foundation

/// Reglages de connexion : URL, modele et bots dans UserDefaults, cles API dans le Keychain.
enum AppSettings {
    static let baseURLKey = "hermes.baseURL"
    static let modelKey = "hermes.model"
    /// Fournisseur du modele choisi (absent : raccourci ou saisie libre).
    static let modelProviderKey = "hermes.modelProvider"
    static let apiKeyAccount = "hermes.apiKey"
    static let defaultModel = "hermes-agent"
    /// Bots configures (JSON de `[Bot]`).
    static let botsKey = "hermes.bots"
    /// Filtre de la liste des taches (`BotFilter.storage`) ; decide aussi du bot d'une nouvelle tache.
    static let botFilterKey = "hermes.botFilter"

    static var apiKey: String {
        apiKey(for: nil)
    }

    /// Compte Keychain de la cle d'un bot (nil : bot principal).
    static func apiKeyAccount(for profile: String?) -> String {
        profile.map { "\(apiKeyAccount).\($0)" } ?? apiKeyAccount
    }

    static func apiKey(for profile: String?) -> String {
        KeychainStore.read(account: apiKeyAccount(for: profile)) ?? ""
    }

    static func saveAPIKey(_ value: String, for profile: String? = nil) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.delete(account: apiKeyAccount(for: profile))
        } else {
            try KeychainStore.save(trimmed, account: apiKeyAccount(for: profile))
        }
    }

    /// Teste la connexion avec ces valeurs, puis les enregistre seulement si le serveur repond :
    /// une saisie erronee ne doit pas ecraser une cle valide. Renvoie les modeles du serveur.
    static func testAndSave(baseURL: String, apiKey key: String, model: String,
                            defaults: UserDefaults = .standard,
                            client: HermesAPIClient = HermesAPIClient(),
                            allowLocal: Bool = ServerAddressValidator.allowsLocalByDefault) async throws -> [String] {
        // Adresse refusee : AUCUNE requete n'est envoyee (et rien n'est enregistre).
        let validation = ServerAddressValidator.validate(baseURL, allowLocal: allowLocal)
        if let reason = validation.refusal { throw HermesError.addressRefused(reason) }
        guard let normalized = validation.normalized, let url = HermesAPIClient.normalizedBaseURL(normalized)
        else { throw HermesError.invalidBaseURL }
        let configuration = HermesConfiguration(
            baseURL: url,
            apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model
        )
        let models = try await client.listModels(configuration: configuration)
        try saveAPIKey(key)
        defaults.set(normalized, forKey: baseURLKey)
        return models
    }

    /// Adresse enregistree, relue a l'envoi : une valeur que `ServerAddressValidator` refuse
    /// (http, port, chemin, IP…) n'est jamais utilisee, meme si elle vient d'une ancienne version.
    /// Renvoie l'URL normalisee ; leve `addressRefused` ou `invalidBaseURL`.
    static func validatedBaseURL(defaults: UserDefaults = .standard,
                                 allowLocal: Bool = ServerAddressValidator.allowsLocalByDefault) throws -> URL {
        let stored = defaults.string(forKey: baseURLKey) ?? ""
        let validation = ServerAddressValidator.validate(stored, allowLocal: allowLocal)
        if let reason = validation.refusal {
            // Aucune adresse enregistree : message d'adresse manquante plutot que de refus.
            if reason == .empty { throw HermesError.invalidBaseURL }
            throw HermesError.addressRefused(reason)
        }
        guard let normalized = validation.normalized, let url = HermesAPIClient.normalizedBaseURL(normalized)
        else { throw HermesError.invalidBaseURL }
        return url
    }

    /// Configuration du bot principal (`profile` nil) ou d'un bot ; echoue si l'URL est absente,
    /// invalide ou refusee par le validateur. Un bot utilise sa propre cle : le Mac refuse celle
    /// du principal sous `/p/<profil>/`.
    static func configuration(profile: String? = nil, defaults: UserDefaults = .standard,
                              allowLocal: Bool = ServerAddressValidator.allowsLocalByDefault) throws -> HermesConfiguration {
        let url = try validatedBaseURL(defaults: defaults, allowLocal: allowLocal)
        let storedProvider = defaults.string(forKey: modelProviderKey)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let storedModel = defaults.string(forKey: modelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HermesConfiguration(
            baseURL: url,
            apiKey: apiKey(for: profile),
            model: storedModel.isEmpty ? defaultModel : storedModel,
            profile: profile,
            // Un fournisseur sans modele n'a pas de sens : migration d'une ancienne valeur = repli.
            provider: storedModel.isEmpty ? nil : storedProvider
        )
    }

    /// Les reglages demandent-ils un test avant d'etre enregistres ? Oui des que l'adresse ou la cle
    /// saisies different de ce qui est enregistre. Une cle videe n'a pas besoin de test (suppression).
    static func connectionNeedsTest(baseURL: String, apiKey key: String, defaults: UserDefaults = .standard,
                                    storedKey: String? = nil) -> Bool {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = storedKey ?? apiKey
        let normalized = ServerAddressValidator.validate(trimmedURL).normalized ?? trimmedURL
        let urlChanged = !trimmedURL.isEmpty && normalized != (defaults.string(forKey: baseURLKey) ?? "")
        let keyChanged = !trimmedKey.isEmpty && trimmedKey != stored
        return urlChanged || keyChanged
    }

    // MARK: - Bots

    static func bots(defaults: UserDefaults = .standard) -> [Bot] {
        guard let data = defaults.data(forKey: botsKey),
              let bots = try? JSONDecoder().decode([Bot].self, from: data)
        else { return [] }
        return bots
    }

    static func saveBots(_ bots: [Bot], defaults: UserDefaults = .standard) {
        let sorted = bots.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        defaults.set(try? JSONEncoder().encode(sorted), forKey: botsKey)
    }

    /// Teste l'acces au bot (`GET /p/<profil>/api/sessions`), puis enregistre le bot et sa cle.
    /// Cle vide : celle deja enregistree pour ce bot.
    static func testAndSaveBot(_ bot: Bot, apiKey key: String, defaults: UserDefaults = .standard,
                               client: HermesAPIClient = HermesAPIClient()) async throws {
        var configuration = try self.configuration(profile: bot.profile, defaults: defaults)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { configuration.apiKey = trimmed }
        _ = try await client.listSessions(limit: 1, configuration: configuration)
        if !trimmed.isEmpty { try saveAPIKey(trimmed, for: bot.profile) }
        var bots = self.bots(defaults: defaults).filter { $0.profile != bot.profile }
        bots.append(bot)
        saveBots(bots, defaults: defaults)
    }

    /// Retire le bot de l'app (rien n'est supprime sur le Mac).
    static func removeBot(profile: String, defaults: UserDefaults = .standard) {
        saveBots(bots(defaults: defaults).filter { $0.profile != profile }, defaults: defaults)
        KeychainStore.delete(account: apiKeyAccount(for: profile))
        if defaults.string(forKey: botFilterKey) == profile { defaults.removeObject(forKey: botFilterKey) }
    }
}
