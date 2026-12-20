import SwiftUI

/// Reglages : identifiant iroh de cet iPhone, a autoriser sur le Mac (`hermes pocket-link allow <id>`).
/// Affiche seulement quand l'adresse saisie est en `hermes-iroh://`.
struct IrohDeviceIDRow: View {
    @State private var deviceID: String?
    @State private var failed = false
    @ScaledMetric(relativeTo: .footnote) private var monoSize = 13.0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Identifiant de cet appareil").textRole(.meta).foregroundStyle(Theme.inkTertiary)
            if let deviceID {
                Text(deviceID)
                    .font(.system(size: monoSize, design: .monospaced))
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
            } else if failed {
                Text("Indisponible : le trousseau n'est pas lisible pour l'instant.")
                    .textRole(.meta).foregroundStyle(Theme.inkTertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .task {
            if let id = try? IrohTransport.deviceEndpointID() { deviceID = id } else { failed = true }
        }
    }
}
