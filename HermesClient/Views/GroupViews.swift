import SwiftUI

/// Section « Groupes » de la liste : groupes de discussion des bots affiches par le filtre.
struct GroupsSection: View {
    @ObservedObject var directory: GroupDirectory
    let filter: BotFilter
    let bots: [Bot]

    var body: some View {
        let rooms = directory.rooms(matching: filter)
        if !rooms.isEmpty {
            Section {
                ForEach(rooms) { room in
                    NavigationLink(value: room) {
                        GroupRow(room: room, hostLabel: filter == .all && room.host != nil
                                 ? Bot.label(for: room.host, in: bots) : nil)
                    }
                }
            } header: {
                SectionLabel("Groupes")
            }
        }
    }
}

private struct GroupRow: View {
    let room: GroupRoom
    let hostLabel: String?
    @ScaledMetric private var iconWidth = 28.0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "person.3.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.brandInk)
                .frame(width: iconWidth, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(room.name).textRole(.body).foregroundStyle(Theme.ink).lineLimit(1)
                HStack(spacing: 6) {
                    if let hostLabel {
                        Text(hostLabel).textRole(.metaStrong).foregroundStyle(Theme.brandInk).lineLimit(1)
                        Text(verbatim: "·")
                    }
                    Text(room.detailSummary).lineLimit(1)
                }
                .textRole(.meta)
                .foregroundStyle(Theme.inkTertiary)
            }
        }
        .frame(minHeight: Theme.target)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Fil d'un groupe de discussion : messages des bots, saisie, Arreter et Continuer.
struct GroupChatView: View {
    @StateObject private var viewModel: GroupChatViewModel
    @State private var draft = ""
    @FocusState private var inputFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    /// Sujet de depart a renvoyer si l'envoi a echoue juste apres la creation.
    @ObservedObject private var topicRetry: TopicRetry

    init(room: GroupRoom, topicRetry: TopicRetry? = nil) {
        _viewModel = StateObject(wrappedValue: GroupChatViewModel(room: room))
        _topicRetry = ObservedObject(wrappedValue: topicRetry ?? TopicRetry.none)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let purpose = viewModel.activity.purpose {
                        Text(purpose)
                            .textRole(.meta)
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    ForEach(viewModel.events) { event in
                        GroupEventView(event: event) { id in
                            Task { await viewModel.continueDiscussion(id) }
                        }
                    }
                    if let pending = viewModel.pending {
                        GroupBubble(text: pending, mine: true).opacity(0.6)
                    }
                    if let label = viewModel.activity.label {
                        Label(label, systemImage: "ellipsis.bubble")
                            .textRole(.meta)
                            .foregroundStyle(Theme.inkTertiary)
                            .symbolEffect(.pulse)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, Theme.margin)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: viewModel.events.count) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .onChange(of: viewModel.pending) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .overlay {
                if viewModel.isLoading, viewModel.events.isEmpty {
                    ProgressView()
                } else if viewModel.events.isEmpty, let error = viewModel.errorMessage {
                    EmptyState(symbol: "exclamationmark.triangle", title: "Groupe indisponible", message: error)
                } else if viewModel.events.isEmpty {
                    EmptyState(symbol: "person.3", title: "Aucun message",
                               message: "Écris au groupe : ses bots se répondent entre eux.")
                }
            }
        }
        .background(Theme.stage.ignoresSafeArea())
        .safeAreaBar(edge: .bottom) { composer }
        .navigationTitle(viewModel.room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Membres", systemImage: "person.2") {
                    ForEach(viewModel.room.members, id: \.memberID) { member in
                        Text(member.name)
                    }
                }
                .frame(minWidth: Theme.target, minHeight: Theme.target)
            }
        }
        .tint(Theme.brandInk)
        .safeAreaInset(edge: .top) {
            if topicRetry.isPending {
                VStack(alignment: .leading, spacing: 8) {
                    NoticeStrip(text: TopicRetry.failureMessage, tone: .danger)
                    Text(TopicRetry.notKeptNotice).textRole(.caption).foregroundStyle(Theme.inkTertiary)
                    Button("Renvoyer") { Task { await topicRetry.resend(); await viewModel.refresh() } }
                        .buttonStyle(.secondaryAction)
                        .disabled(topicRetry.isSending)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.margin)
            } else if let error = viewModel.errorMessage, !viewModel.events.isEmpty {
                NoticeStrip(text: error, tone: .danger)
                    .padding(.horizontal, Theme.margin)
            }
        }
        .onAppear { viewModel.start() }
        .onDisappear {
            viewModel.stop()
            ReadMarkers.shared.markSeen(room: viewModel.room, seq: viewModel.latestSeq)
        }
        .onChange(of: viewModel.events.count) {
            ReadMarkers.shared.markSeen(room: viewModel.room, seq: viewModel.latestSeq)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { viewModel.start() } else { viewModel.stop() }
        }
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !viewModel.isSending }
    private var working: Bool { viewModel.activity.working || viewModel.activity.label != nil }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("", text: $draft, prompt: Text("Message au groupe").foregroundStyle(Theme.inkTertiary), axis: .vertical)
                .accessibilityLabel("Message au groupe")
                .textRole(.body)
                .foregroundStyle(Theme.ink)
                .lineLimit(1...6)
                .focused($inputFocused)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Theme.elevated, in: .rect(cornerRadius: Theme.Radius.composer))
                .overlay { RoundedRectangle(cornerRadius: Theme.Radius.composer).strokeBorder(Theme.stroke) }

            if working, draft.isEmpty {
                Button {
                    Task { await viewModel.stopDiscussion() }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.onBrand)
                        .frame(width: 36, height: 36)
                        .background(Theme.brand, in: .circle)
                        .frame(minWidth: Theme.target, minHeight: Theme.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Arrêter la discussion")
            } else {
                Button {
                    let text = draft
                    draft = ""
                    Task {
                        if await !viewModel.send(text) { draft = text }
                    }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.onBrand)
                        .frame(width: 36, height: 36)
                        .background(Theme.brand, in: .circle)
                        .frame(minWidth: Theme.target, minHeight: Theme.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .opacity(canSend ? 1 : 0.4)
                .disabled(!canSend)
                .accessibilityLabel("Envoyer au groupe")
                .sensoryFeedback(.impact, trigger: viewModel.isSending)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private static let bottomID = "bottom"
}

private struct GroupEventView: View {
    let event: GroupEvent
    let onContinue: (String) -> Void

    var body: some View {
        switch event.kind {
        case .user:
            GroupBubble(text: event.text, mine: true)
        case let .member(name):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    AgentTile(name: name, size: 24)
                    Text(name).textRole(.metaStrong).foregroundStyle(Theme.ink)
                    Text(event.createdAt, format: .dateTime.hour().minute())
                        .textRole(.caption).monospacedDigit().foregroundStyle(Theme.inkTertiary)
                }
                MarkdownText(text: event.text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        case let .paused(discussionEventID, canContinue):
            HStack(spacing: 10) {
                Label(event.text, systemImage: "pause.circle")
                    .textRole(.meta)
                    .foregroundStyle(Theme.inkTertiary)
                if canContinue {
                    Button("Continuer") { onContinue(discussionEventID) }
                        .buttonStyle(.secondaryAction)
                }
            }
        case .stopped:
            Label(event.text, systemImage: "stop.circle")
                .textRole(.meta)
                .foregroundStyle(Theme.inkTertiary)
        }
    }
}

private struct GroupBubble: View {
    let text: String
    let mine: Bool

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(MarkdownText.inline(text))
                .textRole(.body)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.bubble, in: .rect(cornerRadius: Theme.Radius.bubble))
                .textSelection(.enabled)
        }
        .accessibilityLabel("Toi : \(text)")
    }
}
