import SwiftUI
import UserNotifications

@main
struct HermesClientApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = ConversationStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Classes d'accessibilite attendues (cle API arriere-plan, jeton gestion ecran deverrouille).
        // Non destructive et jamais hors protected data : differee si le lancement est en arriere-plan verrouille.
        Theme.installAppearance()
        KeychainMigration.run()
        KeychainMigration.observeProtectedData()
        // Exports Markdown laisses dans le dossier temporaire par un lancement precedent.
        ConversationExport.cleanUp()
        #if DEBUG
        // Preconfiguration de dev : `devicectl ... launch` avec DEVICECTL_CHILD_HERMES_BASE_URL /
        // DEVICECTL_CHILD_HERMES_API_KEY / DEVICECTL_CHILD_HERMES_PROJECTS (ou SIMCTL_CHILD_*).
        // Absent des builds Release.
        let env = ProcessInfo.processInfo.environment
        if let url = env["HERMES_BASE_URL"], !url.isEmpty {
            UserDefaults.standard.set(url, forKey: AppSettings.baseURLKey)
        }
        if let key = env["HERMES_API_KEY"], !key.isEmpty {
            try? AppSettings.saveAPIKey(key)
        }
        // JSON `[{"name": "...", "path": "/Users/..."}]` : projets ajoutes s'ils manquent.
        if let json = env["HERMES_PROJECTS"], let data = json.data(using: .utf8),
           let seeds = try? JSONDecoder().decode([ProjectSeed].self, from: data) {
            ConversationStore.shared.importProjects(seeds.map { Project(name: $0.name, path: $0.path) })
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
                .safeLinks()
                .privacyShield()
        }
        // Passage en arriere-plan : l'ecriture de l'historique doit etre terminee avant la suspension.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { store.flush() }
        }
        // Actualisation en arriere-plan accordee par iOS : recupere les resultats des taches
        // terminees sur le Mac et les notifie.
        .backgroundTask(.appRefresh(RunMonitor.refreshID)) {
            await RunMonitor.refreshInBackground()
        }
    }
}

#if DEBUG
private struct ProjectSeed: Decodable {
    let name: String
    let path: String?
}
#endif

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// Toucher une notification ouvre la tache concernee.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        guard let raw = response.notification.request.content.userInfo["conversationID"] as? String,
              let id = UUID(uuidString: raw)
        else { return }
        await MainActor.run {
            NotificationCenter.default.post(name: RunNotifier.openTask, object: id)
        }
    }

    /// App au premier plan : la tache est deja visible, pas de bandeau.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }
}
