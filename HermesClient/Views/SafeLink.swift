import SwiftUI
import UIKit

/// Regles d'ouverture des liens d'un Markdown venu de l'agent, de pages web ou d'autres bots.
enum SafeLink {
    /// Hote de l'adresse reglee (seul hote autorise en `http`).
    static var trustedHost: String? {
        let raw = UserDefaults.standard.string(forKey: AppSettings.baseURLKey) ?? ""
        return HermesAPIClient.normalizedBaseURL(raw)?.host?.lowercased()
    }

    /// `https` partout ; `http` seulement vers l'hote de l'adresse reglee. Tout le reste est refuse.
    static func isAllowed(_ url: URL, trustedHost: String? = SafeLink.trustedHost) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return true }
        if scheme == "http", let trusted = trustedHost?.lowercased() { return host == trusted }
        return false
    }

    /// Hote reel de la cible, affiche dans la confirmation.
    static func displayHost(_ url: URL) -> String { url.host(percentEncoded: false) ?? url.absoluteString }

    /// Le texte d'un lien ressemble-t-il a une adresse (`https://…` ou `exemple.fr/…`) ?
    /// Renvoie son hote, ou nil.
    static func hostLookedLike(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let host = URL(string: candidate)?.host?.lowercased(), host.contains(".") else { return nil }
        return host
    }

    /// Confirmation avant ouverture : affiche l'hote reel. Presentee depuis le controleur le plus haut
    /// (une feuille ouverte n'est pas recouverte par une alerte posee sur la racine SwiftUI).
    @MainActor
    static func confirmAndOpen(_ url: URL) {
        guard let top = topViewController() else { return }
        let host = UIHostingController(rootView: SafeLinkConfirmation(
            host: displayHost(url), address: url.absoluteString,
            cancel: { [weak top] in top?.presentedViewController?.dismiss(animated: true) },
            open: { [weak top] in
                top?.presentedViewController?.dismiss(animated: true)
                UIApplication.shared.open(url)
            }))
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        top.present(host, animated: true)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

extension View {
    /// Filtre global des liens : refuse les schemas non autorises, demande confirmation pour les autres.
    func safeLinks() -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard SafeLink.isAllowed(url) else { return .handled }
            Task { @MainActor in SafeLink.confirmAndOpen(url) }
            return .handled
        })
    }
}

/// Confirmation d'ouverture : l'hote reel en SF Mono d'abord, l'adresse complete en dessous.
private struct SafeLinkConfirmation: View {
    let host: String
    let address: String
    let cancel: () -> Void
    let open: () -> Void
    @ScaledMetric(relativeTo: .title3) private var hostSize = 22.0
    @ScaledMetric(relativeTo: .footnote) private var addressSize = 12.0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Ouvrir ce lien ?").textRole(.pageTitle).foregroundStyle(Theme.ink)
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Hôte")
                    Text(host)
                        .font(.system(size: hostSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                    Text(address)
                        .font(.system(size: addressSize, design: .monospaced))
                        .foregroundStyle(Theme.inkTertiary)
                        .textSelection(.enabled)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.card))
                .accessibilityElement(children: .combine)
                Button(action: open) { Text("Ouvrir").frame(maxWidth: .infinity) }
                    .buttonStyle(.primaryAction)
                Button(action: cancel) { Text("Annuler").frame(maxWidth: .infinity) }
                    .buttonStyle(.secondaryAction)
            }
            .padding(Theme.margin)
        }
        .background(Theme.elevated.ignoresSafeArea())
    }
}
