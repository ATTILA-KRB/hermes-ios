import SwiftUI
import WidgetKit

struct TasksEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct TasksProvider: TimelineProvider {
    func placeholder(in context: Context) -> TasksEntry {
        TasksEntry(date: .now, snapshot: .make(running: 1, items: [
            .init(id: UUID(), number: 7, title: "Résumer les mails du jour", state: .running, updatedAt: .now),
            .init(id: UUID(), number: 6, title: "Préparer la revue hebdo", state: .done, updatedAt: .now),
        ]))
    }

    func getSnapshot(in context: Context, completion: @escaping (TasksEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : TasksEntry(date: .now, snapshot: .read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TasksEntry>) -> Void) {
        // L'app recharge la timeline a chaque changement ; reprise toutes les 30 min en secours.
        let entry = TasksEntry(date: .now, snapshot: .read())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

/// Couleurs du widget. L'extension n'embarque ni Theme.swift ni les polices : on reproduit ici,
/// en dur, les valeurs sombres de HermesClient/Views/Theme.swift (seule exception a la regle des litteraux).
private enum WidgetPalette {
    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }
    /// Theme.stage (sombre).
    static let stage = hex(0x07071A)
    /// Theme.ink et ses echelles secondaire (0,72) et tertiaire (0,62).
    static let ink = hex(0xF2F2F2)
    static let inkSecondary = hex(0xF2F2F2).opacity(0.72)
    static let inkTertiary = hex(0xF2F2F2).opacity(0.62)
    /// Theme.brandInk (sombre) et Theme.danger (sombre).
    static let brandInk = hex(0x8585FF)
    static let danger = hex(0xFF8080)
}

private extension WidgetSnapshot.State {
    var symbol: String {
        switch self {
        case .running: "circle.dotted"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .interrupted: "pause.circle"
        }
    }
    var label: String {
        switch self {
        case .running: "En cours"
        case .done: "Terminée"
        case .failed: "Échec"
        case .interrupted: "Interrompue"
        }
    }
}

struct TasksWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TasksEntry

    private var snapshot: WidgetSnapshot { entry.snapshot }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(snapshot.running > 0 ? "Hermes · \(snapshot.running) en cours" : "Hermes · rien en cours")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text("\(snapshot.running)").font(.title2.bold())
                    Text("en cours").font(.system(size: 8))
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(snapshot.running > 0 ? "\(snapshot.running) en cours" : "Rien en cours").font(.headline)
                if let first = snapshot.items.first {
                    Text(first.title).font(.caption).lineLimit(2).privacySensitive()
                }
            }
        default:
            list
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Hermes", systemImage: "bolt.horizontal.circle")
                    .font(.caption.weight(.semibold)).foregroundStyle(WidgetPalette.brandInk)
                Spacer()
                Text(snapshot.running > 0 ? "\(snapshot.running) en cours" : "Au calme")
                    .font(.caption.weight(.semibold)).foregroundStyle(WidgetPalette.ink)
            }
            if snapshot.items.isEmpty {
                Text("Aucune tâche").font(.footnote).foregroundStyle(WidgetPalette.inkTertiary)
            }
            ForEach(snapshot.items.prefix(family == .systemSmall ? 2 : 4)) { item in
                HStack(spacing: 6) {
                    Image(systemName: item.state.symbol)
                        .foregroundStyle(item.state == .failed ? WidgetPalette.danger : WidgetPalette.inkSecondary)
                        .accessibilityLabel(item.state.label)
                    Text(item.title).font(.footnote).foregroundStyle(WidgetPalette.ink).lineLimit(1).privacySensitive()
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HermesTasks", provider: TasksProvider()) { entry in
            TasksWidgetView(entry: entry).containerBackground(WidgetPalette.stage, for: .widget)
        }
        .configurationDisplayName("Tâches Hermes")
        .description("Tâches en cours et dernières terminées sur le Mac.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline, .accessoryCircular])
    }
}

@main
struct HermesWidgetsBundle: WidgetBundle {
    var body: some Widget { TasksWidget() }
}
