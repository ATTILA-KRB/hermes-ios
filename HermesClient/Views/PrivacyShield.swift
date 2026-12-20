import SwiftUI
import UIKit

/// Masque de confidentialite : quand la scene n'est plus active, un ecran neutre couvre tout (feuilles comprises)
/// pour que l'instantane du selecteur d'apps ne montre pas les conversations.
/// Pose dans une fenetre dediee, car une superposition SwiftUI ne recouvre pas les feuilles presentees.
enum PrivacyShield {
    static func shouldCover(_ phase: ScenePhase) -> Bool { phase != .active }

    @MainActor private static var windows: [ObjectIdentifier: UIWindow] = [:]

    @MainActor
    static func setCovering(_ covering: Bool) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            let key = ObjectIdentifier(scene)
            if covering {
                guard windows[key] == nil else { continue }
                let window = UIWindow(windowScene: scene)
                window.windowLevel = .alert + 1
                let host = UIHostingController(rootView: ShieldView())
                host.view.backgroundColor = UIColor(Theme.canvas)
                window.rootViewController = host
                window.isHidden = false
                windows[key] = window
            } else if let window = windows.removeValue(forKey: key) {
                window.isHidden = true
            }
        }
    }
}

private struct ShieldView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill").font(.system(size: 28, weight: .medium)).foregroundStyle(Theme.inkSecondary)
            Text("Hermes").textRole(.wordmark).foregroundStyle(Theme.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        .accessibilityElement(children: .combine)
    }
}

private struct PrivacyShieldModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase, initial: true) { _, phase in
                PrivacyShield.setCovering(PrivacyShield.shouldCover(phase))
            }
            // Filet : le masque ne doit jamais rester pose sur une scene redevenue active.
            .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in
                PrivacyShield.setCovering(false)
            }
    }
}

extension View {
    func privacyShield() -> some View { modifier(PrivacyShieldModifier()) }
}
