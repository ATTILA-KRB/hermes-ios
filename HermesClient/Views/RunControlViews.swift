import SwiftUI

/// Tout ce qui touche au controle d'une reponse en cours, sous celle-ci : consignes envoyees, decisions
/// deja prises (resume fige) et demande en attente (approbation ou question).
struct RunControlSection: View {
    let message: ChatMessage
    var isBusy = false
    var errorText: String?
    var onChoice: (String) -> Void = { _ in }
    var onAnswer: (String) -> Void = { _ in }

    var body: some View {
        let steers = message.steers ?? []
        let log = message.controlLog ?? []
        if message.isAwaitingDecision || !steers.isEmpty || !log.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(steers.enumerated()), id: \.offset) { _, text in
                    Label {
                        Text("Consigne : \(text)").textRole(.ui).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "arrow.turn.down.right")
                    }
                    .foregroundStyle(Theme.inkSecondary)
                    .accessibilityElement(children: .combine)
                }
                ForEach(Array(log.enumerated()), id: \.offset) { _, record in
                    Label(record.text, systemImage: record.denied == true ? "xmark.circle" : "checkmark.circle")
                        .textRole(.ui)
                        .foregroundStyle(Theme.inkSecondary)
                }
                if message.isAwaitingDecision, let control = message.pendingControl {
                    switch control.kind {
                    case .approval:
                        ApprovalPrompt(control: control, isBusy: isBusy, errorText: errorText, onChoice: onChoice)
                    case .clarify:
                        ClarifyPrompt(control: control, isBusy: isBusy, errorText: errorText, onAnswer: onAnswer)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Carte unique des encarts de controle : fond carte, barre laterale facultative.
private struct ControlCard<Content: View>: View {
    var bar: Color?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card))
            .overlay(alignment: .leading) {
                if let bar { Rectangle().fill(bar).frame(width: 3) }
            }
            .clipShape(.rect(cornerRadius: Theme.Radius.card))
    }
}

/// Encart d'approbation : ce que l'agent veut faire (texte expurgé tel que reçu) et les choix permis.
struct ApprovalPrompt: View {
    let control: PendingControl
    var isBusy = false
    var errorText: String?
    let onChoice: (String) -> Void
    @State private var confirmsAlways = false

    var body: some View {
        ControlCard(bar: Theme.caution) {
            Label("L’agent attend ton autorisation", systemImage: "hand.raised")
                .textRole(.uiStrong)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let detail = control.detail {
                Text(detail).textRole(.body).foregroundStyle(Theme.ink)
            }
            if let command = control.command {
                Text(command)
                    .font(.system(size: 14, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.layer(8), in: .rect(cornerRadius: Theme.Radius.control))
            }
            VStack(spacing: 8) {
                ForEach(control.approvalOptions, id: \.self) { choice in
                    optionButton(choice)
                }
            }
            .disabled(isBusy)
            if isBusy { ProgressView().controlSize(.small) }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .textRole(.meta)
                    .foregroundStyle(Theme.danger)
            }
        }
        .confirmationDialog("Toujours autoriser ?", isPresented: $confirmsAlways, titleVisibility: .visible) {
            Button("Toujours autoriser") { onChoice("always") }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Hermes ne te redemandera plus pour ce type d’action.")
        }
    }

    @ViewBuilder
    private func optionButton(_ choice: String) -> some View {
        switch choice {
        case "once":
            Button { onChoice("once") } label: {
                Label("Autoriser une fois", systemImage: "checkmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(.primaryAction)
        case "session":
            Button { onChoice("session") } label: {
                Label("Autoriser pour la session", systemImage: "clock").frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondaryAction)
        case "always":
            Button { confirmsAlways = true } label: {
                Label("Toujours autoriser", systemImage: "infinity").frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondaryAction)
        default:
            Button(role: .destructive) { onChoice("deny") } label: {
                Label("Refuser", systemImage: "xmark.circle")
                    .textRole(.uiStrong)
                    .foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, minHeight: Theme.target)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Encart de question : texte de l'agent, choix proposés s'il y en a, réponse libre.
struct ClarifyPrompt: View {
    let control: PendingControl
    var isBusy = false
    var errorText: String?
    let onAnswer: (String) -> Void
    @State private var reply = ""

    var body: some View {
        ControlCard(bar: nil) {
            Label("L’agent te pose une question", systemImage: "questionmark.bubble")
                .textRole(.uiStrong)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if let question = control.question {
                Text(question).textRole(.body).foregroundStyle(Theme.ink).textSelection(.enabled)
            }
            VStack(spacing: 8) {
                ForEach(control.choices, id: \.self) { choice in
                    Button { onAnswer(choice) } label: {
                        Text(choice).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.secondaryAction)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("", text: $reply, prompt: Text("Ta réponse").foregroundStyle(Theme.inkTertiary), axis: .vertical)
                    .accessibilityLabel("Ta réponse")
                    .textRole(.body)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Theme.layer(7), in: .rect(cornerRadius: Theme.Radius.control))
                Button {
                    onAnswer(reply)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.onBrand)
                        .frame(width: Theme.target, height: Theme.target)
                        .background(Theme.brand, in: .circle)
                        .opacity(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Envoyer la réponse")
            }
            .disabled(isBusy)
            if isBusy { ProgressView().controlSize(.small) }
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle")
                    .textRole(.meta)
                    .foregroundStyle(Theme.danger)
            }
        }
    }
}
