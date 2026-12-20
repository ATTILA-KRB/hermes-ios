import SwiftUI

// MARK: - Salles

/// Salles de discussion des bots (lecture + envoi existant), liste dense avec non lus.
struct RoomsPage: View {
    @ObservedObject private var groups = GroupDirectory.shared
    @ObservedObject private var markers = ReadMarkers.shared
    @AppStorage(AppSettings.botsKey) private var botsData: Data?
    @State private var loaded = false
    @State private var showsNewGroup = false
    @State private var opened: OpenedGroup?
    /// Pile de la page : la coquille y pousse une salle ouverte depuis le panneau.
    @Binding var path: [GroupRoom]

    private var bots: [Bot] { Bot.decode(botsData) }

    var body: some View {
        NavigationStack(path: $path) {
            List(groups.rooms) { room in
                NavigationLink(value: room) {
                    RoomRow(room: room, hostLabel: room.host.map { Bot.label(for: $0, in: bots) },
                            unread: markers.hasUnread(room: room))
                }
                .flatRow()
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
            }
            .listStyle(.plain)
            .stagePage()
            .tint(Theme.brandInk)
            .navigationTitle("Salles")
            .navigationDestination(for: GroupRoom.self) { room in GroupChatView(room: room) }
            .navigationDestination(item: $opened) { GroupChatView(room: $0.room, topicRetry: $0.retry) }
            .shellBand()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Nouveau groupe", systemImage: "person.3.sequence") { showsNewGroup = true }
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .sheet(isPresented: $showsNewGroup) {
                NewGroupView(bots: bots) { opened = OpenedGroup(room: $0, retry: $1) }
            }
            .overlay {
                if groups.rooms.isEmpty {
                    if loaded {
                        EmptyState(symbol: "person.3", title: "Aucune salle",
                            message: "Les salles de discussion créées sur le Mac apparaîtront ici. Touche « Nouveau groupe » pour en créer une. Un bot dont le gateway n’expose pas les salles n’en affiche aucune.")
                    } else {
                        ProgressView().tint(Theme.inkSecondary)
                    }
                }
            }
            .refreshable { await reload() }
            .task { await reload(minimumInterval: 10) }
        }
    }

    private func reload(minimumInterval: TimeInterval = 0) async {
        await groups.load(minimumInterval: minimumInterval)
        markers.seed(rooms: groups.rooms)
        loaded = true
    }
}

private struct RoomRow: View {
    let room: GroupRoom
    let hostLabel: String?
    let unread: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "person.3.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.inkSecondary)
                .frame(width: 40, height: 40)
                .background(Theme.layer(8), in: .rect(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(room.name).textRole(.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(room.updatedAt, format: shortStamp(room.updatedAt))
                        .textRole(.caption).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                }
                HStack(alignment: .center, spacing: 6) {
                    if let hostLabel {
                        Text(hostLabel).foregroundStyle(Theme.brandInk).lineLimit(1)
                        Text(verbatim: "·")
                    }
                    Text(room.detailSummary).lineLimit(1)
                    Spacer(minLength: 8)
                    if unread {
                        StatusChip(text: "Nouveau", tone: .brand)
                    }
                }
                .textRole(.meta)
                .foregroundStyle(Theme.inkTertiary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: Theme.target)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(room.name), \(room.detailSummary)\(unread ? ", nouveaux messages" : "")")
    }
}
