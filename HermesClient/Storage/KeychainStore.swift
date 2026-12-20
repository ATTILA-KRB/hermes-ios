import Foundation
import Security

/// Stockage minimal de secrets dans le Keychain iOS.
enum KeychainStore {
    private static let service = "com.attilakrb.hermesclient"

    enum KeychainError: LocalizedError {
        case unexpectedStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case let .unexpectedStatus(status):
                return "Erreur Keychain (\(status))."
            }
        }
    }

    static func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Points d'appel Security, remplacables en test pour simuler un echec (appareil verrouille).
    nonisolated(unsafe) static var itemAdd: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
    nonisolated(unsafe) static var itemUpdate: (CFDictionary, CFDictionary) -> OSStatus = { SecItemUpdate($0, $1) }

    /// Rang de robustesse (plus grand = plus strict). Sert a ne JAMAIS retrograder une classe.
    static func strictness(_ accessibility: String) -> Int {
        let ranks: [String: Int] = [
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String: 5,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String: 4,
            kSecAttrAccessibleWhenUnlocked as String: 3,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String: 2,
            kSecAttrAccessibleAfterFirstUnlock as String: 1,
        ]
        return ranks[accessibility] ?? 0 // Always*, inconnue
    }

    /// INVARIANT : ecriture non destructive. Jamais de `SecItemDelete` avant une ecriture reussie :
    /// `SecItemUpdate` (valeur + classe) si l'element existe, sinon `SecItemAdd`. En cas d'echec
    /// (ex. `errSecInteractionNotAllowed`, appareil verrouille) l'ancienne valeur reste lisible.
    /// `accessibility` par defaut : lisible apres le premier deverrouillage (taches d'arriere-plan).
    /// Le jeton de gestion, inutile en arriere-plan, demande l'appareil deverrouille.
    static func save(_ value: String, account: String,
                     accessibility: CFString = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) throws {
        let data = Data(value.utf8)
        let changes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility,
        ]
        var status = itemUpdate(baseQuery(account: account) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var query = baseQuery(account: account)
            query.merge(changes) { $1 }
            status = itemAdd(query as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    /// Classe d'accessibilite actuelle d'un element (`kSecAttrAccessible`), nil s'il est absent.
    static func accessibility(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any]
        else { return nil }
        return attributes[kSecAttrAccessible as String] as? String
    }

    static func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
