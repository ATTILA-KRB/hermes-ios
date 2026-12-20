import Foundation

/// Sections de l'onglet « Plus », dans l'ordre d'affichage.
enum NavMoreSection: CaseIterable {
    case mac, management, settings, about

    var title: String {
        switch self {
        case .mac: "Mac"
        case .management: "Gestion"
        case .settings: "Réglages"
        case .about: "À propos"
        }
    }
}

/// Écrans « capacités » du Mac, poussés dans la pile de l'onglet « Plus ».
enum NavMacEntry: CaseIterable {
    case status, cron, skills, toolsets, models

    var title: String {
        switch self {
        case .status: "État du Mac"
        case .cron: "Tâches planifiées"
        case .skills: "Skills"
        case .toolsets: "Outils"
        case .models: "Modèles"
        }
    }

    var symbol: String {
        switch self {
        case .status: "desktopcomputer"
        case .cron: "clock.arrow.2.circlepath"
        case .skills: "sparkles"
        case .toolsets: "wrench.and.screwdriver"
        case .models: "cpu"
        }
    }
}

/// Choix du bot visé par les écrans « Mac » (nil = bot principal).
enum NavBotChoice {
    struct Option: Equatable { let profile: String?; let name: String }

    /// Clé du bot choisi (un nom de profil, rien de sensible).
    static let storageKey = "nav.more.profile"

    static func options(bots: [Bot]) -> [Option] {
        [Option(profile: nil, name: Bot.principalName)] + bots.map { Option(profile: $0.profile, name: $0.name) }
    }

    /// Le sélecteur n'a de sens que s'il y a au moins un bot en plus du principal.
    static func showsPicker(bots: [Bot]) -> Bool { !bots.isEmpty }

    /// Profil effectif : le bot choisi s'il existe encore, sinon le principal.
    static func resolve(_ selected: String?, bots: [Bot]) -> String? {
        guard let selected, !selected.isEmpty, bots.contains(where: { $0.profile == selected }) else { return nil }
        return selected
    }

    static func profile(fromStored value: String) -> String? { value.isEmpty ? nil : value }
    static func stored(_ profile: String?) -> String { profile ?? "" }
}

/// Textes et formats partagés (pluriels, états, erreurs).
enum NavText {
    /// « 1 message », « 2 messages » (0 et 1 au singulier, règle française).
    static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n < 2 ? singular : plural)"
    }

    /// État du gateway : symbole + libellé, jamais la couleur seule.
    static func gateway(_ running: Bool?) -> (symbol: String, label: String) {
        switch running {
        case true?: ("checkmark.circle.fill", "En marche")
        case false?: ("pause.circle", "Arrêté")
        case nil: ("questionmark.circle", "Inconnu")
        }
    }

    /// Message du bandeau d'erreur de sauvegarde (nil si rien à signaler).
    static func saveErrorMessage(_ cause: String?) -> String? {
        guard let cause = cause?.trimmingCharacters(in: .whitespacesAndNewlines), !cause.isEmpty else { return nil }
        return "Sauvegarde impossible : \(cause). Tes données restent en mémoire et une nouvelle tentative aura lieu à la prochaine modification."
    }

    /// Titre d'une colonne du kanban (« in_progress » → « In progress »).
    static func statusTitle(_ status: String) -> String {
        let spaced = status.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}
