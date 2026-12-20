import SwiftUI
import UIKit

/// En-tete de fiche : etat, duree, numero de tache. Un seul filet, dessous.
struct SheetHeader: View {
    let state: TaskState?
    var startedAt: Date?
    var seconds: Double?
    let number: Int

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StateMark(state: state).font(.system(size: 13))
                Text(state?.label ?? "Nouvelle").textRole(.metaStrong).foregroundStyle(Theme.ink)
                Group {
                    if state == .running, let startedAt {
                        Text(startedAt, style: .timer)
                    } else if let seconds {
                        Text(TaskFormat.duration(seconds))
                    }
                }
                .textRole(.meta)
                .monospacedDigit()
                .foregroundStyle(Theme.inkSecondary)
                Spacer()
                Text("N° \(TaskFormat.number(number))")
                    .textRole(.label)
                    .foregroundStyle(Theme.inkTertiary)
                    .accessibilityLabel("Tâche numéro \(number)")
            }
            .padding(.bottom, 12)
            .accessibilityElement(children: .combine)
            Rule()
        }
    }
}

/// Demande de l'utilisateur : bulle a droite sur la couche « bulle ».
struct PromptPlate: View {
    let text: String
    var attachments: [ChatAttachment] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(attachments) { attachment in
                Label(attachment.filename, systemImage: attachment.kind == .image ? "photo" : "doc")
                    .textRole(.meta)
                    .foregroundStyle(Theme.inkSecondary)
                    .lineLimit(1)
            }
            Text(text)
                .textRole(.body)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
        }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.bubble, in: .rect(cornerRadius: Theme.Radius.bubble))
            .modifier(BubbleWidth(fraction: 0.82))
            .contextMenu {
                Button("Copier", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
            }
    }
}

/// Limite la largeur du contenu a une fraction de la largeur proposee, alignee a droite.
private struct BubbleWidth: ViewModifier {
    let fraction: CGFloat

    func body(content: Content) -> some View {
        BubbleWidthLayout(fraction: fraction) { content }
    }
}

private struct BubbleWidthLayout: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let width = proposal.width.map { $0 * fraction }
        let size = subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width * fraction, height: bounds.height))
        subview.place(at: CGPoint(x: bounds.maxX - size.width, y: bounds.minY), anchor: .topLeading,
                      proposal: ProposedViewSize(width: size.width, height: size.height))
    }
}

/// Reponse de l'agent en pleine largeur, a plat, suivie de ses outils.
struct AnswerView: View {
    let message: ChatMessage
    /// Non nil sur la derniere reponse quand elle peut etre relancee.
    var onRetry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !message.text.isEmpty {
                MarkdownText(text: message.text)
                    .contextMenu {
                        Button("Copier la réponse", systemImage: "doc.on.doc") {
                            Pasteboard.copy(message.text)
                        }
                    }
            } else if message.isStreaming, message.tools.isEmpty {
                // Le repere de l'en-tete tourne deja : pas de second indicateur ici.
                Text("L’agent prépare sa réponse…").textRole(.ui).foregroundStyle(Theme.inkSecondary)
            }

            if let note {
                VStack(alignment: .leading, spacing: 12) {
                    Text(MarkdownText.inline(note))
                        .textRole(message.state == .failed ? .body : .ui)
                        .foregroundStyle(message.state == .failed ? Theme.ink : Theme.caution)
                    if let onRetry {
                        Button("Réessayer", systemImage: "arrow.clockwise", action: onRetry)
                            .buttonStyle(.secondaryAction)
                    }
                }
            }

            if !message.tools.isEmpty {
                ToolTable(tools: message.tools)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Texte d'erreur, ou mention d'arret volontaire.
    private var note: String? {
        if let error = message.errorText { return error }
        return message.wasStopped == true ? "Arrêtée avant la fin." : nil
    }
}

/// Appels d'outils : lignes compactes depliables sous une etiquette, sans cadre.
struct ToolTable: View {
    let tools: [ToolActivity]
    @State private var expanded: Set<UUID> = []
    @State private var showsAll = false
    @ScaledMetric private var toolColumn: CGFloat = 76
    @ScaledMetric private var payloadIndent: CGFloat = 22

    /// Une longue serie terminee se replie (comme les groupes d'outils du desktop) ;
    /// pendant l'execution, tout reste visible.
    private var isCollapsible: Bool {
        tools.count > Self.collapseThreshold && tools.allSatisfy(\.isFinished)
    }
    static let collapseThreshold = 4

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SectionLabel("Outils")
            Text("\(tools.count)").textRole(.meta).monospacedDigit().foregroundStyle(Theme.inkTertiary)
            Spacer()
            if isCollapsible {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.inkTertiary)
                    .rotationEffect(.degrees(showsAll ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCollapsible {
                Button { showsAll.toggle() } label: {
                    header.frame(minHeight: Theme.target).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Outils, \(tools.count)")
                .accessibilityHint(showsAll ? "Réduire la liste" : "Afficher la liste")
            } else {
                header.padding(.bottom, 4).accessibilityElement(children: .combine)
            }
            if !isCollapsible || showsAll {
                ForEach(tools) { tool in
                    row(tool)
                }
            }
        }
    }

    /// Ligne repliee : etat, outil, resume, duree. Depliee : arguments et resultat du Mac.
    private func row(_ tool: ToolActivity) -> some View {
        let isExpanded = expanded.contains(tool.id)
        let hasPayload = tool.arguments != nil || tool.result != nil
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if isExpanded { expanded.remove(tool.id) } else { expanded.insert(tool.id) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StateMark(state: tool.state).font(.system(size: 12))
                        .accessibilityLabel(tool.state.label)
                    Text(tool.tool)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .frame(minWidth: toolColumn, alignment: .leading)
                    Text(TaskFormat.toolDetail(tool.detail))
                        .font(.system(size: 13, weight: .regular, design: .monospaced))
                        .foregroundStyle(Theme.inkSecondary)
                        .lineLimit(isExpanded ? nil : 1)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(tool.seconds.map { TaskFormat.duration($0) } ?? (tool.isFinished ? "" : "…"))
                        .textRole(.meta)
                        .monospacedDigit()
                        .foregroundStyle(Theme.inkTertiary)
                    if hasPayload {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.inkTertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: Theme.target - 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(hasPayload ? (isExpanded ? "Réduire le détail" : "Afficher tout le détail") : "")
            if isExpanded {
                if let arguments = tool.arguments { payload("Arguments", arguments) }
                if let result = tool.result { payload("Résultat", result) }
            }
        }
        .padding(.vertical, 6)
    }

    private func payload(_ title: LocalizedStringKey, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).textRole(.metaStrong).foregroundStyle(Theme.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                TruncatedMonoText(text: text, font: .system(size: 12, weight: .regular, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.leading, payloadIndent)
    }
}
