import UIKit
import UniformTypeIdentifiers

/// Point d'entree unique pour copier du texte : jamais synchronise via le presse-papiers universel
/// (`localOnly`) et efface automatiquement apres 120 s.
enum Pasteboard {
    static let lifetime: TimeInterval = 120

    /// Options de copie (exposees pour les tests).
    static func options(now: Date = Date()) -> [UIPasteboard.OptionsKey: Any] {
        [.localOnly: true, .expirationDate: now.addingTimeInterval(lifetime)]
    }

    static func copy(_ text: String, to pasteboard: UIPasteboard = .general, now: Date = Date()) {
        pasteboard.setItems([[UTType.utf8PlainText.identifier: text]], options: options(now: now))
    }
}
