import SwiftUI

// Primitives du lot « pages du Mac » : ligne libelle / valeur, bouton destructif, chargement en ligne.

/// Ligne d'information d'une carte : libelle a gauche, valeur a droite en chiffres tabulaires.
/// Passe en vertical aux grandes tailles de texte pour que rien ne se tronque.
struct InfoRow: View {
    let label: String
    let value: String
    var mono = false

    init(_ label: String, _ value: String, mono: Bool = false) {
        self.label = label
        self.value = value
        self.mono = mono
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                labelText
                Spacer(minLength: 8)
                valueText.multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                labelText
                valueText
            }
        }
        .frame(minHeight: Theme.target)
        .accessibilityElement(children: .combine)
    }

    private var labelText: some View {
        Text(label).textRole(.ui).foregroundStyle(Theme.ink)
    }

    @ViewBuilder private var valueText: some View {
        if mono {
            Text(value).font(.system(.footnote, design: .monospaced)).foregroundStyle(Theme.inkSecondary)
                .textSelection(.enabled)
        } else {
            Text(value).textRole(.ui).monospacedDigit().foregroundStyle(Theme.inkSecondary)
                .textSelection(.enabled)
        }
    }
}

/// Action destructive : couche d'encre, texte et symbole en rouge de danger.
struct DangerButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .textRole(.uiStrong)
            .foregroundStyle(Theme.danger)
            .padding(.horizontal, 16)
            .frame(minHeight: Theme.target)
            .background(Theme.layer(configuration.isPressed ? 14 : 8), in: .rect(cornerRadius: Theme.Radius.control))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

extension ButtonStyle where Self == DangerButtonStyle {
    static var dangerAction: DangerButtonStyle { DangerButtonStyle() }
}

/// Ligne de liste transparente qui porte un bouton pleine largeur.
extension View {
    func actionRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 4, leading: Theme.margin, bottom: 4, trailing: Theme.margin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// Ligne sans fond ni filet, a la marge de page (etats vides, bandeaux, chargement).
    func bareRow() -> some View {
        listRowInsets(EdgeInsets(top: 6, leading: Theme.margin, bottom: 6, trailing: Theme.margin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Chargement en ligne.
struct InlineLoading: View {
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(text).textRole(.ui).foregroundStyle(Theme.inkSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: Theme.target)
        .accessibilityElement(children: .combine)
    }
}
