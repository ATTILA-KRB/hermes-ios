import Foundation
import WidgetKit

/// Publie l'etat des taches pour les widgets (App Group) et rafraichit leur timeline.
enum WidgetBridge {
    static let kind = "HermesTasks"

    static func snapshot(for conversations: [Conversation], now: Date = Date()) -> WidgetSnapshot {
        let sorted = conversations.filter { !$0.isBotChat }.sorted { $0.updatedAt > $1.updatedAt }
        let running = sorted.filter { $0.state == .running }
        let items = sorted.prefix(WidgetSnapshot.maxItems).map { conversation in
            WidgetSnapshot.Item(id: conversation.id, number: conversation.number, title: conversation.title,
                                state: conversation.state.widgetState, updatedAt: conversation.updatedAt)
        }
        return .make(running: running.count, items: items, now: now)
    }

    /// Publie si le contenu a change : `generatedAt` ne compte pas dans la comparaison.
    static func shouldPublish(_ snapshot: WidgetSnapshot, after last: WidgetSnapshot?) -> Bool {
        guard let last else { return true }
        return !snapshot.hasSameContent(as: last)
    }

    @MainActor
    static func publish(_ conversations: [Conversation]) {
        let snapshot = snapshot(for: conversations)
        guard shouldPublish(snapshot, after: lastPublished) else { return }
        lastPublished = snapshot
        snapshot.write()
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }

    @MainActor private static var lastPublished: WidgetSnapshot?
}

extension TaskState {
    var widgetState: WidgetSnapshot.State {
        switch self {
        case .running: .running
        case .done: .done
        case .failed: .failed
        case .interrupted: .interrupted
        }
    }
}
