import SwiftUI

/// Premier lancement : relier l'app au serveur Hermes en trois etapes.
/// L'adresse n'est enregistree qu'apres un test reussi, ce qui fait apparaitre la fiche.
struct WelcomeView: View {
    @State private var url = ""
    @State private var apiKey = AppSettings.apiKey
    @State private var connection: ConnectionState = .idle
    @State private var advanced = false
    @State private var pairing: PairingViewModel.Step?
    @ScaledMetric private var logoSize = 96.0
    @ScaledMetric(relativeTo: .footnote) private var monoSize = 13.0

    var body: some View {
        Form {
            Section {
                VStack(spacing: 12) {
                    Image("Logo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: logoSize, height: logoSize)
                        .clipShape(.rect(cornerRadius: 22))
                        .accessibilityHidden(true)
                    Text("Hermes").textRole(.wordmark).foregroundStyle(Theme.ink)
                    Text("Confie des tâches à ton agent, depuis l’iPhone.")
                        .textRole(.ui)
                        .foregroundStyle(Theme.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                Button {
                    pairing = .scanning
                } label: {
                    Label("Scanner le QR code du Mac", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primaryAction)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                Button("Coller le lien d’appairage") { pairing = .pasting }
                    .buttonStyle(.secondaryAction)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } header: {
                SectionLabel("Appairer avec ton Mac")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sur le Mac, lance cette commande : elle affiche un QR code et un lien.")
                    Text("hermes pocket-link pair")
                        .font(.system(size: monoSize, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                }
                .textRole(.meta).foregroundStyle(Theme.inkTertiary)
            }

            Section {
                DisclosureGroup(isExpanded: $advanced) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Adresse du serveur").textRole(.meta).foregroundStyle(Theme.inkTertiary)
                        TextField("https://mon-mac.tailnet.ts.net", text: $url, axis: .vertical)
                            .font(.system(size: 15, weight: .regular, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("L’adresse HTTPS de ton Mac, par exemple celle que donne `tailscale serve`.")
                            .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                        Text("Clé API").textRole(.meta).foregroundStyle(Theme.inkTertiary)
                        SecureField("Clé API", text: $apiKey)
                            .textRole(.ui)
                            .foregroundStyle(Theme.ink)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("Elle reste dans le trousseau de l’iPhone. Laisse vide si le serveur n’en demande pas.")
                            .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                        if connection != .idle {
                            ConnectionStatusRow(state: connection)
                        }
                        Button("Tester et continuer") {
                            Task { await connect() }
                        }
                        .buttonStyle(.primaryAction)
                        .frame(maxWidth: .infinity)
                        .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || connection == .testing)
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Adresse HTTPS (avancé)").textRole(.ui).foregroundStyle(Theme.ink)
                }
                .cardRow()
            }
        }
        .stagePage()
        .tint(Theme.brandInk)
        .navigationTitle("Relier Hermes")
        .sheet(item: $pairing) { start in
            PairingView(model: PairingViewModel(start: start))
        }
    }

    private func connect() async {
        connection = .testing
        do {
            let models = try await AppSettings.testAndSave(
                baseURL: url, apiKey: apiKey,
                model: UserDefaults.standard.string(forKey: AppSettings.modelKey) ?? AppSettings.defaultModel
            )
            connection = .connected(models: models.count)
        } catch {
            connection = .failed(HermesError.describe(error))
        }
    }
}

#Preview {
    NavigationStack { WelcomeView() }
}
