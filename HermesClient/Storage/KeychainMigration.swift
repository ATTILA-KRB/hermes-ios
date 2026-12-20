import Foundation
import LocalAuthentication
import os
import Security
import UIKit

/// Migration versionnee du Keychain, jouee une fois au lancement.
///
/// Invariants (ADR-0001, README) :
/// - cle API (principal et bots) : `AfterFirstUnlockThisDeviceOnly`, lisible en arriere-plan
///   ecran verrouille (suivi des taches, BGAppRefresh) : ne JAMAIS la durcir ;
/// - jeton de gestion `hmc_` : `WhenUnlockedThisDeviceOnly` (inutile en arriere-plan) ;
/// - aucun secret n'est synchronise iCloud ni sauvegarde : tous `ThisDeviceOnly`.
///
/// INVARIANT : migration Keychain non destructive, jamais hors protected data.
/// - elle ne tourne que si `UIApplication.isProtectedDataAvailable` ; sinon elle est differee a
///   `protectedDataDidBecomeAvailable` (lancement arriere-plan appareil verrouille = `Add`/`Update`
///   en `WhenUnlocked` impossibles) ;
/// - elle passe par `SecItemUpdate` (jamais delete-puis-add) : un echec laisse la valeur lisible
///   et la version non ecrite (retente plus tard) ;
/// - elle journalise (os_log, niveau notice, `.public`) UNIQUEMENT : versions lue/cible, resultat et, par
///   element migre, un libelle fixe de categorie + ancienne/nouvelle classe. JAMAIS de valeur, de compte
///   ni de service (les comptes des bots portent le nom du profil) ;
/// - elle ne retrograde aucune classe : un element deja plus strict que l'attendu est laisse tel quel.
enum KeychainMigration {
    static let versionKey = "hermes.keychainVersion"
    static let currentVersion = 1

    private static let logger = Logger(subsystem: "com.attilakrb.hermesclient", category: "keychain-migration")
    /// Observateur de test : recoit chaque message journalise (memes chaines que le journal).
    nonisolated(unsafe) static var logSink: ((String) -> Void)?

    enum Outcome: String {
        case done = "effectuée", deferred = "reportée", upToDate = "déjà à jour"
    }

    static func summaryMessage(read: Int, target: Int, outcome: Outcome) -> String {
        "Migration Keychain : version lue \(read), version cible \(target), résultat \(outcome.rawValue)"
    }

    static func itemMessage(account: String, from: String, to: CFString) -> String {
        "Migration Keychain : \(categoryLabel(account: account)), classe \(className(from)) -> \(className(to as String))"
    }

    /// Libelle FIXE : le compte lui-meme n'est jamais reutilise.
    static func categoryLabel(account: String) -> String {
        if account == AppSettings.mgmtTokenAccount { return "jeton gestion" }
        if account == AppSettings.apiKeyAccount { return "clé API" }
        return "clé de bot"
    }

    static func className(_ accessibility: String) -> String {
        let names: [String: String] = [
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String: "WhenPasscodeSetThisDeviceOnly",
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String: "WhenUnlockedThisDeviceOnly",
            kSecAttrAccessibleWhenUnlocked as String: "WhenUnlocked",
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String: "AfterFirstUnlockThisDeviceOnly",
            kSecAttrAccessibleAfterFirstUnlock as String: "AfterFirstUnlock",
        ]
        return names[accessibility] ?? "autre"
    }

    private static func emit(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        logSink?(message)
    }

    /// Donnees protegees disponibles (appareil deverrouille au moins une fois / ecran deverrouille).
    static var isProtectedDataAvailable: Bool {
        if Thread.isMainThread { return MainActor.assumeIsolated { UIApplication.shared.isProtectedDataAvailable } }
        return DispatchQueue.main.sync { MainActor.assumeIsolated { UIApplication.shared.isProtectedDataAvailable } }
    }

    /// Rejoue la migration des que les donnees protegees deviennent disponibles (premier plan).
    @MainActor static func observeProtectedData() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil, queue: .main) { _ in run() }
    }

    /// Compte -> classe d'accessibilite attendue. Les cles des bots sont decouvertes depuis la liste des bots.
    static func expectedAccessibility(bots: [Bot]) -> [String: CFString] {
        var map: [String: CFString] = [
            AppSettings.apiKeyAccount: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            AppSettings.mgmtTokenAccount: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        for bot in bots {
            map[AppSettings.apiKeyAccount(for: bot.profile)] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        return map
    }

    /// Reecrit les elements dont la classe differe de l'attendue. Renvoie les comptes migres.
    /// Un element illisible (appareil verrouille) est laisse tel quel et retente au lancement suivant.
    @discardableResult
    static func run(defaults: UserDefaults = .standard, bots: [Bot]? = nil,
                    protectedDataAvailable: Bool = isProtectedDataAvailable) -> [String] {
        let readVersion = defaults.integer(forKey: versionKey)
        guard protectedDataAvailable else {
            emit(summaryMessage(read: readVersion, target: currentVersion, outcome: .deferred))
            return []
        }
        guard readVersion < currentVersion else {
            emit(summaryMessage(read: readVersion, target: currentVersion, outcome: .upToDate))
            return []
        }
        let known = bots ?? Bot.decode(defaults.data(forKey: AppSettings.botsKey))
        var migrated: [String] = []
        var complete = true
        for (account, wanted) in expectedAccessibility(bots: known).sorted(by: { $0.key < $1.key }) {
            guard let current = KeychainStore.accessibility(account: account) else { continue }
            guard current != wanted as String else { continue }
            // Jamais de retrogradation : on ne migre que vers une classe au moins aussi stricte.
            // Seule exception : une cle API trop stricte (WhenUnlocked) est ramenee a AfterFirstUnlock
            // ThisDeviceOnly, plancher requis pour l'arriere-plan ; jamais plus bas (pas de Always).
            let isBackgroundFloor = (wanted as String) == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
                && KeychainStore.strictness(current) <= KeychainStore.strictness(kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
                && KeychainStore.strictness(current) >= KeychainStore.strictness(wanted as String)
            guard KeychainStore.strictness(wanted as String) >= KeychainStore.strictness(current) || isBackgroundFloor
            else { continue }
            guard let value = KeychainStore.read(account: account) else { complete = false; continue }
            do {
                try KeychainStore.save(value, account: account, accessibility: wanted)
                migrated.append(account)
                emit(itemMessage(account: account, from: current, to: wanted))
            } catch {
                complete = false
            }
        }
        if complete { defaults.set(currentVersion, forKey: versionKey) }
        emit(summaryMessage(read: readVersion, target: currentVersion, outcome: complete ? .done : .deferred))
        return migrated
    }
}

/// Secret protege par biometrie, reserve au scope `write` du proxy (v2 : le CLI du proxy le refuse
/// tant que l'ADR v2 n'existe pas). `.biometryCurrentSet` : invalide si l'enrolement biometrique change.
/// Jamais lu en arriere-plan : la lecture declenche Face ID / Touch ID.
enum BiometricKeychain {
    static let writeTokenAccount = "hermes.mgmtWriteToken"
    private static let service = "com.attilakrb.hermesclient.biometric"

    enum BiometricError: LocalizedError, Equatable {
        case unavailable
        case cancelled
        case status(OSStatus)

        var errorDescription: String? {
            switch self {
            case .unavailable: "Face ID / Touch ID indisponible sur cet appareil."
            case .cancelled: "Authentification annulée."
            case let .status(code): "Erreur Keychain (\(code))."
            }
        }
    }

    static func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &error)
        else { throw BiometricError.unavailable }
        return control
    }

    static var isAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    static func save(_ value: String, account: String = writeTokenAccount) throws {
        guard isAvailable else { throw BiometricError.unavailable }
        delete(account: account)
        var query = base(account)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessControl as String] = try accessControl()
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw BiometricError.status(status) }
    }

    /// Affiche l'invite biometrique (`reason`) puis renvoie le secret.
    static func read(account: String = writeTokenAccount, reason: String) throws -> String? {
        let context = LAContext()
        context.localizedReason = reason
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess: return (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
        case errSecItemNotFound: return nil
        case errSecUserCanceled, errSecAuthFailed: throw BiometricError.cancelled
        case let status: throw BiometricError.status(status)
        }
    }

    static func delete(account: String = writeTokenAccount) {
        SecItemDelete(base(account) as CFDictionary)
    }

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
}
