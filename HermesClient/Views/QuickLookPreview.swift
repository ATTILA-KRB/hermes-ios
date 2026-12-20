import QuickLook
import SwiftUI

/// Apercu QuickLook plein ecran d'un fichier local (export Markdown, piece jointe) avec partage natif.
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        // Bouton Fermer explicite (le geste de balayage ne suffit pas, notamment avec VoiceOver).
        let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { _ in context.coordinator.onClose?() })
        close.accessibilityLabel = "Fermer"
        controller.navigationItem.leftBarButtonItem = close
        return UINavigationController(rootViewController: controller)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        context.coordinator.url = url
        context.coordinator.onClose = { dismiss() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        var onClose: (() -> Void)?
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
