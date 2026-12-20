import SwiftUI

/// Section « Bots » des reglages : un bot par profil Hermes du Mac (`/p/<profil>/`).
/// La feuille d'edition est presentee par `SettingsView` : une `.sheet` posee sur une `Section`
/// de `Form` ferme la feuille des reglages au lieu de s'ouvrir.
struct BotsSection: View {
    @AppStorage(AppSettings.botsKey) private var botsData: Data?
    @Binding var editing: BotEditTarget?
    @ScaledMetric(relativeTo: .footnote) private var monoSize = 13.0
    let onRemoved: (String) -> Void

    private var bots: [Bot] { Bot.decode(botsData) }

    var body: some View {
        Section {
            ForEach(bots) { bot in
                Button {
                    editing = .edit(bot)
                } label: {
                    HStack(spacing: 12) {
                        AgentTile(name: bot.name, size: 32)
                        Text(bot.name).textRole(.ui).foregroundStyle(Theme.ink)
                        Spacer(minLength: 8)
                        Text(bot.profile)
                            .font(.system(size: monoSize, design: .monospaced))
                            .foregroundStyle(Theme.inkTertiary)
                    }
                    .frame(minHeight: Theme.target)
                    .contentShape(.rect)
                    .accessibilityElement(children: .combine)
                }
                .foregroundStyle(Theme.ink)
                .cardRow()
                .swipeActions {
                    Button("Retirer", role: .destructive) { remove(bot) }
                }
            }
            Button("Ajouter un bot", systemImage: "plus") { editing = .new }
                .textRole(.ui)
                .foregroundStyle(Theme.brandInk)
                .frame(minHeight: Theme.target)
                .cardRow()
        } header: {
            SectionLabel("Bots")
        } footer: {
            Text("Un bot est un profil Hermes du Mac. Il lui faut sa propre clé API (API_SERVER_KEY dans le .env du profil). Touche « Ajouter un bot » pour en relier un. Retirer un bot ne supprime rien sur le Mac.")
                .textRole(.meta).foregroundStyle(Theme.inkTertiary)
        }
    }

    private func remove(_ bot: Bot) {
        AppSettings.removeBot(profile: bot.profile)
        onRemoved(bot.profile)
    }
}

enum BotEditTarget: Identifiable {
    case new
    case edit(Bot)

    var id: String {
        switch self {
        case .new: "new"
        case let .edit(bot): bot.profile
        }
    }
}

struct BotEditView: View {
    @Environment(\.dismiss) private var dismiss
    let target: BotEditTarget

    @State private var name = ""
    @State private var profile = ""
    @State private var key = ""
    @State private var connection: ConnectionState = .idle
    @ScaledMetric(relativeTo: .footnote) private var monoSize = 13.0

    private var isNew: Bool { if case .new = target { true } else { false } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ConnectionStatusRow(state: connection)
                        .cardRow()
                }
                Section {
                    TextField("Nom", text: $name)
                        .textRole(.ui)
                        .cardRow()
                    LabeledContent {
                        TextField("main", text: $profile)
                            .font(.system(size: monoSize, design: .monospaced))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .disabled(!isNew)
                    } label: {
                        Text("Profil").textRole(.ui).foregroundStyle(Theme.ink)
                    }
                    .cardRow()
                    LabeledContent {
                        SecureField(isNew ? "Requise" : "Inchangée", text: $key)
                            .textRole(.ui)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } label: {
                        Text("Clé API").textRole(.ui).foregroundStyle(Theme.ink)
                    }
                    .cardRow()
                } footer: {
                    Text("Le profil est le nom du dossier ~/.hermes/profiles/<profil> sur le Mac. Le bot est enregistré après un test réussi.")
                        .textRole(.meta).foregroundStyle(Theme.inkTertiary)
                }
            }
            .stagePage()
            .tint(Theme.brandInk)
            .navigationTitle(isNew ? "Nouveau bot" : name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tester et enregistrer") {
                        Task { await save() }
                    }
                    .disabled(Bot.normalizedProfile(profile) == nil || connection == .testing)
                }
            }
            .onAppear {
                if case let .edit(bot) = target {
                    name = bot.name
                    profile = bot.profile
                }
            }
        }
    }

    private func save() async {
        guard let normalized = Bot.normalizedProfile(profile) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bot = Bot(profile: normalized, name: trimmedName.isEmpty ? normalized : trimmedName)
        connection = .testing
        do {
            try await AppSettings.testAndSaveBot(bot, apiKey: key)
            connection = .connected(models: 0)
            await SessionSync.refresh(store: .shared)
            dismiss()
        } catch {
            connection = .failed(HermesError.describe(error))
        }
    }
}
