import Foundation
import Security

/// Cle secrete iroh de l'appareil : 32 octets aleatoires, crees une fois, gardes dans le Trousseau.
/// Son EndpointId (cle publique) est ce que le Mac autorise (`hermes pocket-link allow <id>`).
enum IrohDeviceKey {
    static let account = "hermes.iroh.deviceKey"

    enum KeyError: Error, Equatable {
        case randomFailed
    }

    /// Les 32 octets de la cle ; la cree et l'enregistre au premier appel. Lisible apres le premier
    /// deverrouillage (l'actualisation en arriere-plan en a besoin). Si l'ecriture echoue, l'erreur remonte :
    /// jamais de cle ephemere, l'identite de l'appareil doit rester stable.
    static func loadOrCreate(account: String = account) throws -> Data {
        if let stored = KeychainStore.read(account: account), let data = decode(stored) { return data }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw KeyError.randomFailed
        }
        try KeychainStore.save(encode(Data(bytes)), account: account)
        return Data(bytes)
    }

    static func encode(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// 64 caracteres hexadecimaux -> 32 octets ; nil sinon.
    static func decode(_ text: String) -> Data? {
        guard text.utf8.count == 64 else { return nil }
        var out = Data(capacity: 32)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}
