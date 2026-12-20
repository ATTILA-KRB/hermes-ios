import SwiftUI

/// Troncature des contenus tres longs (code, resultats d'outils) pour garder l'affichage fluide.
enum RenduTruncation {
    static let limit = 20_000

    /// Texte tronque a `limit` caracteres, et indicateur de troncature.
    static func apply(_ text: String, limit: Int = RenduTruncation.limit) -> (text: String, isTruncated: Bool) {
        guard text.utf8.count > limit else { return (text, false) }
        return (String(text.prefix(limit)), true)
    }
}

/// Texte monospace tronque avec bouton « Afficher tout ».
struct TruncatedMonoText: View {
    let text: String
    var font: Font = .system(size: 14, weight: .regular, design: .monospaced)
    @State private var showAll = false

    var body: some View {
        let shown = showAll ? (text, false) : RenduTruncation.apply(text)
        VStack(alignment: .leading, spacing: 6) {
            Text(shown.0).font(font).foregroundStyle(Theme.ink)
            if shown.1 {
                Button("Afficher tout (\(text.count) caractères)") { showAll = true }
                    .textRole(.metaStrong)
                    .foregroundStyle(Theme.brandInk)
                    .frame(minHeight: 44)
            }
        }
    }
}
