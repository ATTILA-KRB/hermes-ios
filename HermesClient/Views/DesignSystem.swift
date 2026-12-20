import SwiftUI

// Primitives de l'interface : une par besoin. Les ecrans composent ces briques et ne redefinissent
// ni rayon, ni remplissage, ni graisse.

// MARK: - Page

extension View {
    /// Fond de scene pour une page ou une liste (remplace le fond groupe du systeme).
    func stagePage() -> some View {
        scrollContentBackground(.hidden).background(Theme.stage.ignoresSafeArea())
    }

    /// Ligne de liste a plat : fond transparent, filet du theme.
    func flatRow() -> some View {
        listRowBackground(Color.clear).listRowSeparatorTint(Theme.hairline)
    }

    /// Ligne de formulaire ou de liste groupee : carte a 4,5 % d'encre.
    func cardRow() -> some View {
        listRowBackground(Theme.card).listRowSeparatorTint(Theme.hairline)
    }
}

/// Etiquette de section : capitales espacees en chasse fixe.
struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .textRole(.label)
            .foregroundStyle(Theme.inkTertiary)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }
}

/// En-tete de page : nom en Oswald, une phrase d'explication au plus.
struct PageHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).textRole(.pageTitle).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).textRole(.ui).foregroundStyle(Theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Carte de lignes

/// Lignes groupees dans une seule carte, separees par des filets. Jamais de carte dans une carte.
struct RowCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.offset) { index, subview in
                    if index > 0 { Rule().padding(.leading, 14) }
                    subview
                }
            }
        }
        .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card))
    }
}

/// Ligne standard d'une carte : pictogramme, titre, detail, element de fin.
struct CardRow<Trailing: View>: View {
    var symbol: String?
    let title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).textRole(.ui).foregroundStyle(Theme.ink)
                if let detail {
                    Text(detail).textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: Theme.target)
        .contentShape(.rect)
    }
}

extension CardRow where Trailing == EmptyView {
    init(symbol: String? = nil, title: String, detail: String? = nil) {
        self.init(symbol: symbol, title: title, detail: detail) { EmptyView() }
    }
}

// MARK: - Etats

/// Ton d'un etat. Toujours double d'un symbole ou d'un texte, jamais la couleur seule.
enum Tone {
    case neutral, brand, ok, caution, danger

    var color: Color {
        switch self {
        case .neutral: Theme.inkSecondary
        case .brand: Theme.brandInk
        case .ok: Theme.ok
        case .caution: Theme.caution
        case .danger: Theme.danger
        }
    }
}

/// Pastille d'etat : point + libelle sur une couche d'encre.
struct StatusChip: View {
    let text: String
    var tone: Tone = .neutral
    var symbol: String?

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(tone.color)
            } else {
                Circle().fill(tone.color).frame(width: 6, height: 6)
            }
            Text(text).textRole(.caption).foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.layer(7), in: .rect(cornerRadius: Theme.Radius.chip))
        .accessibilityElement(children: .combine)
    }
}

/// Compteur de non lus : le nombre porte l'information.
struct CountBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : String(count))
            .textRole(.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.onBrand)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Theme.brand, in: .capsule)
            .accessibilityHidden(true)
    }
}

/// Tuile d'agent : initiale sur une couleur stable derivee du nom (comme les tuiles du desktop).
struct AgentTile: View {
    let name: String
    var size: CGFloat = 28

    var body: some View {
        Text(name.trimmingCharacters(in: .whitespaces).prefix(1).uppercased())
            .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.color(for: name), in: .rect(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }

    /// Couleur stable d'un lancement a l'autre (pas `hashValue`, qui change a chaque processus).
    static func color(for name: String) -> Color {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Theme.tiles[sum % Theme.tiles.count]
    }
}

// MARK: - Boutons

/// Action principale : remplie du bleu de marque. Une seule par ecran.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textRole(.uiStrong)
            .foregroundStyle(Theme.onBrand)
            .padding(.horizontal, 18)
            .frame(minHeight: Theme.target)
            .background(Theme.brand.opacity(configuration.isPressed ? 0.82 : 1),
                        in: .rect(cornerRadius: Theme.Radius.control))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Action secondaire : couche d'encre, sans contour.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textRole(.uiStrong)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: Theme.target)
            .background(Theme.layer(configuration.isPressed ? 14 : 8), in: .rect(cornerRadius: Theme.Radius.control))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Bouton d'icone de barre : cible de 44 pt, fond au toucher seulement.
struct ChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Theme.ink)
            .frame(width: Theme.target, height: Theme.target)
            .background(Theme.layer(configuration.isPressed ? 10 : 0), in: .rect(cornerRadius: Theme.Radius.control))
            .contentShape(.rect)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primaryAction: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondaryAction: SecondaryButtonStyle { SecondaryButtonStyle() }
}

extension ButtonStyle where Self == ChromeButtonStyle {
    static var chrome: ChromeButtonStyle { ChromeButtonStyle() }
}

// MARK: - Champs et onglets

/// Champ de recherche a plat, pour un panneau qui n'a pas de barre de navigation.
struct SearchField: View {
    @Binding var text: String
    var prompt = "Rechercher"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.inkTertiary)
                .accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.inkTertiary))
                .accessibilityLabel(prompt)
                .textRole(.ui)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(Theme.layer(6), in: .rect(cornerRadius: Theme.Radius.control))
    }
}

/// Onglets de page : texte, soulignement de marque sous l'onglet actif.
struct PageTabs<Value: Hashable>: View {
    let tabs: [(value: Value, title: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 22) {
            ForEach(tabs, id: \.value) { tab in
                let active = tab.value == selection
                Button { selection = tab.value } label: {
                    Text(tab.title)
                        .textRole(active ? .uiStrong : .ui)
                        .foregroundStyle(active ? Theme.ink : Theme.inkTertiary)
                        .frame(minHeight: Theme.target)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(active ? Theme.brandInk : .clear).frame(height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.margin)
        .overlay(alignment: .bottom) { Rule() }
    }
}

// MARK: - Vide, erreur, chargement

/// Etat vide ou d'erreur : dit ce qui se passe et quoi faire.
struct EmptyState<Actions: View>: View {
    let symbol: String
    let title: String
    var message: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: 52, height: 52)
                .background(Theme.layer(6), in: .rect(cornerRadius: Theme.Radius.card))
                .accessibilityHidden(true)
            Text(title).textRole(.bodyStrong).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            if let message {
                Text(message).textRole(.ui).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions.padding(.top, 6)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
    }
}

extension EmptyState where Actions == EmptyView {
    init(symbol: String, title: String, message: String? = nil) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

/// Bandeau en ligne : avertissement ou erreur au-dessus du contenu, avec sa cause.
struct NoticeStrip: View {
    let text: String
    var tone: Tone = .caution

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: tone == .danger ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tone.color)
                .accessibilityHidden(true)
            Text(text).textRole(.meta).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.layer(7), in: .rect(cornerRadius: Theme.Radius.control))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Dates

/// Heure pour aujourd'hui et hier, date au-dela.
func shortStamp(_ date: Date) -> Date.FormatStyle {
    switch TaskHistory.period(of: date) {
    case .today, .yesterday: .dateTime.hour().minute()
    case .week, .older: .dateTime.day().month(.abbreviated)
    }
}
