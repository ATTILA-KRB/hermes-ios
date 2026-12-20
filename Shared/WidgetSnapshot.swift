import Foundation

/// Instantane des taches pour les widgets : ecrit par l'app, lu par l'extension.
/// Partage via l'App Group ; ne contient que des titres courts (jamais de reponse, ni de cle).
struct WidgetSnapshot: Codable, Equatable {
    enum State: String, Codable { case running, done, failed, interrupted }

    struct Item: Codable, Equatable, Identifiable {
        var id: UUID
        var number: Int?
        var title: String
        var state: State
        var updatedAt: Date
    }

    static let groupID = "group.com.attilakrb.hermesclient"
    static let key = "hermes.widgetSnapshot"
    static let maxItems = 4
    static let maxTitle = 60

    var running: Int
    var generatedAt: Date
    /// Taches les plus recentes d'abord (en cours puis terminees), au plus `maxItems`.
    var items: [Item]

    static let empty = WidgetSnapshot(running: 0, generatedAt: .distantPast, items: [])

    static func make(running: Int, items: [Item], now: Date = Date()) -> WidgetSnapshot {
        let trimmed = items.prefix(maxItems).map { item -> Item in
            var copy = item
            let line = item.title.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            copy.title = line.count > maxTitle ? String(line.prefix(maxTitle)) + "…" : line
            return copy
        }
        return WidgetSnapshot(running: running, generatedAt: now, items: Array(trimmed))
    }

    /// Meme contenu affiche, sans tenir compte de la date de generation (qui change a chaque appel).
    func hasSameContent(as other: WidgetSnapshot) -> Bool {
        running == other.running && items == other.items
    }

    func write(to defaults: UserDefaults? = UserDefaults(suiteName: groupID)) {
        guard let defaults, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    static func read(from defaults: UserDefaults? = UserDefaults(suiteName: groupID)) -> WidgetSnapshot {
        guard let data = defaults?.data(forKey: key),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        else { return .empty }
        return snapshot
    }
}
