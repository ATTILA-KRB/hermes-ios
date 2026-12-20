import Foundation
import SwiftUI

/// Parcours d'appairage : scan ou lien colle -> echange `hermes-pair/1` -> enregistrement -> verification.
@MainActor
final class PairingViewModel: ObservableObject {
    enum Step: Equatable, Identifiable {
        case scanning
        case pasting
        case working
        case success(macName: String?)
        case failed(String)

        var id: String { String(describing: self) }
    }

    @Published private(set) var step: Step
    @Published var pastedLink = ""

    private let transport: PairingTransport
    private let defaults: UserDefaults
    private let deviceName: String
    private let verify: PairingService.Verifier
    private let onPaired: () -> Void
    private var working = false

    init(start: Step = .scanning,
         transport: PairingTransport = IrohPairingTransport(),
         defaults: UserDefaults = .standard,
         deviceName: String? = nil,
         verify: @escaping PairingService.Verifier = PairingService.verifyHealth,
         onPaired: @escaping () -> Void = {}) {
        self.step = start
        self.transport = transport
        self.defaults = defaults
        self.deviceName = deviceName ?? PairingService.deviceName
        self.verify = verify
        self.onPaired = onPaired
    }

    func showPaste() { step = .pasting }
    func showScanner() { step = .scanning }

    /// Un lien (colle ou lu dans un QR code). Un seul appairage a la fois : le scanner relit le meme QR en continu.
    func submit(_ raw: String) async {
        guard !working else { return }
        let link: PairingLink
        switch PairingLink.parse(raw) {
        case let .success(parsed): link = parsed
        case let .failure(failure):
            step = .failed(failure.message)
            return
        }
        working = true
        step = .working
        defer { working = false }
        do {
            let grant = try await PairingService.pair(link: link, deviceName: deviceName, transport: transport,
                                                      defaults: defaults, verify: verify)
            step = .success(macName: grant.macName)
            onPaired()
        } catch {
            step = .failed(Self.message(for: error))
        }
    }

    static func message(for error: Error) -> String {
        if let failure = error as? PairingProtocol.Failure { return failure.message }
        return HermesError.describe(error)
    }
}
