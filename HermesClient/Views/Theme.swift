import CoreText
import SwiftUI
import UIKit

/// Jetons visuels : le langage de l'app desktop (marine, a plat, en couches), mis a l'echelle du
/// toucher. Voir DESIGN.md. Aucune couleur litterale hors de ce fichier.
enum Theme {
    // MARK: Surfaces (du plus profond au plus proche)

    /// Fond de la fenetre : rail et panneau lateral.
    static let canvas = dynamic(dark: 0x0A0A1A, light: 0xEDEDF0)
    /// Scene : le fil de conversation et les pages.
    static let stage = dynamic(dark: 0x07071A, light: 0xFAFAFC)
    /// Surface relevee : zone de saisie, feuilles.
    static let elevated = dynamic(dark: 0x101024, light: 0xFFFFFF)
    /// Surface flottante : menus, bandeaux.
    static let floating = dynamic(dark: 0x202033, light: 0xFFFFFF)
    /// Demande de l'utilisateur dans le fil.
    static let bubble = dynamic(dark: 0x1C1C38, light: 0xE4E4EF)

    // MARK: Encre (echelle AA sur toutes les surfaces)

    static let ink = dynamic(dark: 0xF2F2F2, light: 0x0B0B24)
    static let inkSecondary = ink.opacity(0.72)
    static let inkTertiary = ink.opacity(0.62)
    /// Couche d'encre : 4 % carte, 7 % survol/selection, 10 % filet, 14 % contour.
    static func layer(_ percent: Double) -> Color { ink.opacity(percent / 100) }
    static let card = layer(4.5)
    static let selected = layer(8)
    static let hairline = layer(10)
    static let stroke = layer(14)

    // MARK: Marque et etats

    /// Bleu de marque : remplit l'action principale, les interrupteurs, l'onglet actif.
    static let brand = Color(red: 0, green: 0, blue: 0.949)
    static let onBrand = Color.white
    /// Encre de marque : liens, anneaux, compteurs (bleu clair sur fond sombre).
    static let brandInk = dynamic(dark: 0x8585FF, light: 0x0000F2)
    /// Teinte interactive (couleur d'accent du catalogue).
    static let tint = Color.accentColor
    static let ok = dynamic(dark: 0x3FD68A, light: 0x086B36)
    /// Ambre : attention, tache interrompue, approbation en attente.
    static let caution = dynamic(dark: 0xF2C230, light: 0x8A4B00)
    static let danger = dynamic(dark: 0xFF8080, light: 0xB00C0C)

    /// Fonds des tuiles d'agent : texte blanc lisible sur chacune.
    static let tiles: [Color] = [
        Color(red: 0.00, green: 0.00, blue: 0.95), Color(red: 0.43, green: 0.16, blue: 0.85),
        Color(red: 0.69, green: 0.07, blue: 0.31), Color(red: 0.64, green: 0.25, blue: 0.00),
        Color(red: 0.03, green: 0.42, blue: 0.21), Color(red: 0.00, green: 0.41, blue: 0.42)
    ]

    // MARK: Formes et espaces

    enum Radius {
        static let chip: CGFloat = 5
        static let control: CGFloat = 9
        static let card: CGFloat = 13
        static let bubble: CGFloat = 16
        static let composer: CGFloat = 20
    }

    static let margin: CGFloat = 20
    /// Cible tactile minimale.
    static let target: CGFloat = 44
    static let railWidth: CGFloat = 64

    // MARK: Mouvement (rien ne bouge sous « reduire les animations »)

    static let fast = Animation.easeOut(duration: 0.12)
    static let base = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.18)
    static let drawer = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.26)

    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    /// Barres de navigation : titres dans les polices de l'app. A appeler une fois au lancement.
    static func installAppearance() {
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: Typeface.display.uiFont(size: 34, weight: 400), .kern: -0.6]
        bar.titleTextAttributes = [.font: Typeface.sans.uiFont(size: 17, weight: 620)]
    }
}

// MARK: - Typographie

/// Familles embarquees (OFL) : Oswald pour les noms, Mona Sans pour l'interface. Le code reste en SF Mono.
enum Typeface {
    case display, sans

    var family: String {
        switch self {
        case .display: "Oswald"
        case .sans: "Mona Sans"
        }
    }

    /// Police variable a la graisse demandee (axe `wght`).
    func uiFont(size: CGFloat, weight: CGFloat) -> UIFont {
        let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let descriptor = UIFontDescriptor(fontAttributes: [.family: family, variation: [Self.weightAxis: weight]])
        return UIFont(descriptor: descriptor, size: size)
    }

    /// Identifiant OpenType de l'axe `wght`.
    private static let weightAxis = 2_003_265_652
}

/// Roles typographiques : une echelle courte et fixe, toujours relative a un style dynamique.
enum TextRole {
    /// Mot-symbole et grands titres de page (Oswald).
    case wordmark, pageTitle, sectionTitle
    /// Texte du fil, interface, interface appuyee, meta, legende.
    case body, bodyStrong, ui, uiStrong, meta, metaStrong, caption
    /// Etiquette de section en capitales espacees (chasse fixe, comme le « signal » du desktop).
    case label

    fileprivate var spec: (face: Typeface?, size: CGFloat, weight: CGFloat, style: UIFont.TextStyle) {
        switch self {
        case .wordmark: (.display, 30, 400, .largeTitle)
        case .pageTitle: (.display, 28, 400, .title1)
        case .sectionTitle: (.display, 21, 400, .title3)
        case .body: (.sans, 16, 480, .body)
        case .bodyStrong: (.sans, 16, 640, .body)
        case .ui: (.sans, 15, 500, .subheadline)
        case .uiStrong: (.sans, 15, 640, .subheadline)
        case .meta: (.sans, 13, 500, .footnote)
        case .metaStrong: (.sans, 13, 640, .footnote)
        case .caption: (.sans, 12, 520, .caption1)
        case .label: (nil, 11, 0, .caption2)
        }
    }

    /// Police a la taille de texte dynamique donnee.
    func font(_ size: DynamicTypeSize = .large) -> Font {
        let spec = spec
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let scaled = UIFontMetrics(forTextStyle: spec.style).scaledValue(for: spec.size, compatibleWith: traits)
        guard let face = spec.face else {
            return .system(size: scaled, weight: .medium, design: .monospaced)
        }
        return Font(face.uiFont(size: scaled, weight: spec.weight))
    }

    fileprivate var tracking: CGFloat {
        switch self {
        case .wordmark, .pageTitle: -0.6
        case .sectionTitle: -0.3
        case .label: 0.8
        default: 0
        }
    }
}

private struct RoleFont: ViewModifier {
    let role: TextRole
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.font(role.font(size)).tracking(role.tracking)
    }
}

extension View {
    /// Applique un role typographique ; suit la taille de texte dynamique.
    func textRole(_ role: TextRole) -> some View { modifier(RoleFont(role: role)) }
}

// MARK: - Reperes

/// Filet d'un pixel physique.
struct Rule: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1 / displayScale)
    }
}

/// L'etat se lit a la forme du repere ; la couleur ne fait que le confirmer.
/// `nil` : rien n'a encore ete envoye.
struct StateMark: View {
    let state: TaskState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch state {
        case .done:
            Image(systemName: "circle.fill").foregroundStyle(Theme.ok)
        case .running:
            Image(systemName: "circle.dotted").foregroundStyle(Theme.brandInk)
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
        case .failed:
            Image(systemName: "circle.slash").foregroundStyle(Theme.danger)
        case .interrupted:
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(Theme.caution)
        case nil:
            Image(systemName: "circle").foregroundStyle(Theme.inkTertiary)
        }
    }
}

extension TaskState {
    var label: LocalizedStringKey {
        switch self {
        case .done: "Terminée"
        case .running: "En cours"
        case .failed: "Échec"
        case .interrupted: "Interrompue"
        }
    }
}

enum TaskFormat {
    /// Numero de tache sur quatre chiffres : 0007.
    static func number(_ value: Int) -> String {
        String(format: "%04d", value)
    }

    /// Detail d'un outil sans le pictogramme que le serveur place en tete : le repere d'etat suffit.
    static func toolDetail(_ detail: String?) -> String {
        guard let detail else { return "" }
        let trimmed = detail.drop { character in
            character.isWhitespace || character.unicodeScalars.contains {
                $0.properties.isEmojiPresentation || $0.value == 0xFE0F
            }
        }
        return trimmed.isEmpty ? detail : String(trimmed)
    }

    /// Duree courte : « 4,3 s » sous la minute, « 2 min 05 s » au-dela.
    /// Valeur non finie : « — » ; negative : ramenee a zero.
    static func duration(_ seconds: Double, locale: Locale = .current) -> String {
        guard seconds.isFinite else { return "—" }
        let seconds = max(0, seconds)
        if seconds < 60 {
            return seconds.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " s"
        }
        // Borne haute : `Int(_:)` planterait au-dela de Int.max.
        let total = Int(min(seconds.rounded(), 1e12))
        return "\(total / 60) min \(String(format: "%02d", total % 60)) s"
    }
}
