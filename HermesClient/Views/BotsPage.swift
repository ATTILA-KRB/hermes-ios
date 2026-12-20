import SwiftUI

// MARK: - Bots

/// Liste dense des bots : etat, derniere activite, apercu, non lus.
struct BotsPage: View {
    @ObservedObject var store: ConversationStore
    let onOpen: (BotSummary) -> Void

    @ObservedObject private var markers = ReadMarkers.shared
    @AppStorage(AppSettings.botsKey) private var botsData: Data?
    @State private var management = ManagementViewModel()
    @State private var query = ""

    private var bots: [Bot] { Bot.decode(botsData) }

    private var gateways: [String: Bool] {
        var result: [String: Bool] = [:]
        for profile in management.profiles {
            if let running = profile.gatewayRunning { result[profile.isDefault ? "default" : profile.name] = running }
        }
        return result
    }

    private var rows: [BotSummary] {
        let all = BotSummary.rows(bots: bots, conversations: store.conversations, gateways: gateways) {
            markers.unreadCount(profile: $0, in: store.conversations)
        }
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? all : all.filter { $0.name.localizedStandardContains(needle) || $0.preview.localizedStandardContains(needle) }
    }

    var body: some View {
        NavigationStack {
            List(rows) { row in
                Button { onOpen(row) } label: { BotRow(summary: row) }
                    .foregroundStyle(Theme.ink)
                    .flatRow()
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
            }
            .listStyle(.plain)
            .stagePage()
            .searchable(text: $query, prompt: "Rechercher un bot")
            .navigationTitle("Agents")
            .shellBand()
            .overlay {
                if !query.isEmpty, rows.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "Aucun résultat",
                               message: "Aucun bot ne correspond à « \(query) ».")
                }
            }
            .refreshable {
                await SessionSync.refresh(store: store)
                await management.load()
            }
            .tint(Theme.brandInk)
            .task {
                markers.seed(profiles: [nil] + bots.map(\.profile))
                await SessionSync.refresh(store: store, minimumInterval: 10)
                if AppSettings.managementConfiguration() != nil { await management.load() }
            }
        }
    }
}

private struct BotRow: View {
    let summary: BotSummary

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AgentTile(name: summary.name, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(summary.name)
                        .textRole(.uiStrong)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if summary.gatewayRunning == false {
                        StatusChip(text: "Arrêté", symbol: "pause.circle")
                    }
                    Spacer(minLength: 8)
                    if let date = summary.lastActivity {
                        Text(date, format: shortStamp(date))
                            .textRole(.caption).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                    }
                }
                HStack(alignment: .center, spacing: 6) {
                    StateMark(state: summary.state)
                        .font(.system(size: 11, weight: .medium))
                    Text(summary.preview.isEmpty ? "Aucune conversation" : summary.preview)
                        .textRole(.meta)
                        .foregroundStyle(summary.unread > 0 ? Theme.inkSecondary : Theme.inkTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if summary.unread > 0 { CountBadge(count: summary.unread) }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: Theme.target)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [summary.name]
        if let state = summary.state {
            let label: String
            switch state {
            case .done: label = "terminée"
            case .running: label = "en cours"
            case .failed: label = "échec"
            case .interrupted: label = "interrompue"
            }
            parts.append(label)
        }
        if summary.gatewayRunning == false { parts.append("arrêté") }
        if summary.unread > 0 { parts.append(NavText.count(summary.unread, "non lu", "non lus")) }
        if !summary.preview.isEmpty { parts.append(summary.preview) }
        return parts.joined(separator: ", ")
    }
}
