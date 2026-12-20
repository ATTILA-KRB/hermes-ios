import AVFoundation
import SwiftUI

/// Appairage avec un Mac : scan du QR code, ou lien colle. Presente en feuille depuis l'accueil et les reglages.
struct PairingView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: PairingViewModel
    @State private var cameraUsable = QRScannerView.isUsable
    @ScaledMetric(relativeTo: .subheadline) private var monoSize = 14.0
    @ScaledMetric private var scannerHeight = 280.0

    init(model: @autoclosure @escaping () -> PairingViewModel) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        NavigationStack {
            content
                .stagePage()
                .tint(Theme.brandInk)
                .navigationTitle("Appairer avec un Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(isDone ? "Terminer" : "Annuler") { dismiss() }
                    }
                }
        }
        .task {
            // Premiere demande d'acces a la camera ; un refus bascule sur le lien colle.
            if model.step == .scanning, AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            cameraUsable = QRScannerView.isUsable
            if !cameraUsable, model.step == .scanning { model.showPaste() }
        }
    }

    private var isDone: Bool {
        if case .success = model.step { true } else { false }
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .scanning: scanner
        case .pasting: paste
        case .working: working
        case let .success(macName): success(macName)
        case let .failed(message): failure(message)
        }
    }

    private var command: some View {
        Text("hermes pocket-link pair")
            .font(.system(size: monoSize, design: .monospaced))
            .foregroundStyle(Theme.ink)
            .textSelection(.enabled)
    }

    private var scanner: some View {
        List {
            Section {
                QRScannerView { code in Task { await model.submit(code) } }
                    .frame(height: scannerHeight)
                    .clipShape(.rect(cornerRadius: Theme.Radius.card))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityLabel("Lecteur de QR code")
                    .accessibilityHint("Cadre le QR code affiché dans le terminal du Mac.")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sur le Mac, lance :")
                    command
                    Text("Cadre le QR code affiché dans le terminal.")
                }
                .textRole(.meta).foregroundStyle(Theme.inkTertiary)
            }
            Section {
                Button("Coller le lien d'appairage") { model.showPaste() }
                    .buttonStyle(.secondaryAction)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }

    private var paste: some View {
        List {
            Section {
                TextField("hermes://pair?…", text: $model.pastedLink, axis: .vertical)
                    .font(.system(size: monoSize, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(2...6)
                    .cardRow()
            } header: {
                SectionLabel("Lien d'appairage")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sur le Mac, lance :")
                    command
                    Text("Copie le lien affiché sous le QR code et colle-le ici.")
                }
                .textRole(.meta).foregroundStyle(Theme.inkTertiary)
            }
            Section {
                Button("Appairer") { Task { await model.submit(model.pastedLink) } }
                    .buttonStyle(.primaryAction)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .disabled(model.pastedLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if cameraUsable {
                    Button("Scanner le QR code") { model.showScanner() }
                        .buttonStyle(.secondaryAction)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
    }

    private var working: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Appairage en cours…").textRole(.bodyStrong).foregroundStyle(Theme.ink)
            Text("Connexion au Mac, échange du code, vérification.")
                .textRole(.ui).foregroundStyle(Theme.inkSecondary).multilineTextAlignment(.center)
        }
        .padding(Theme.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func success(_ macName: String?) -> some View {
        EmptyState(symbol: "checkmark", title: macName.map { "Appairé avec \($0)" } ?? "Mac appairé",
                   message: "La clé API et l'accès de gestion sont dans le trousseau de l'iPhone. La connexion a été vérifiée.") {
            StatusChip(text: "Connecté", tone: .ok, symbol: "checkmark")
        }
        .frame(maxHeight: .infinity)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 16) {
            NoticeStrip(text: message, tone: .danger)
            Button("Réessayer") {
                if cameraUsable { model.showScanner() } else { model.showPaste() }
            }
            .buttonStyle(.primaryAction)
            Button("Coller le lien d'appairage") { model.showPaste() }
                .buttonStyle(.secondaryAction)
            Spacer(minLength: 0)
        }
        .padding(Theme.margin)
    }
}
