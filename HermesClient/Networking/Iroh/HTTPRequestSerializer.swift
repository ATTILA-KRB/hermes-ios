import Foundation

/// Serialiseur de requete HTTP/1.1 brute. PUR : aucun reseau.
///
/// Contrat de fil : un flux = une requete, `Host: 127.0.0.1` et `Connection: close` fixes, aucun octet ajoute.
enum HTTPRequestSerializer {
    enum SerializeError: Error, Equatable {
        /// CR, LF ou NUL dans un nom, une valeur d'en-tete, la methode ou la cible : refuse (injection d'en-tete).
        case illegalCharacter
        case invalidMethod
    }

    /// En-tetes que le serialiseur impose lui-meme : ceux de l'appelant sont ignores.
    private static let reserved: Set<String> = ["host", "connection", "content-length", "transfer-encoding"]
    private static let bodyMethods: Set<String> = ["POST", "PUT", "PATCH"]

    /// Ligne de requete + en-tetes + ligne vide. `bodyLength` : taille du corps, nil s'il n'y en a pas.
    static func head(method: String, url: URL, headers: [(name: String, value: String)],
                     bodyLength: Int?) throws -> Data {
        let method = method.uppercased()
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isLetter }) else { throw SerializeError.invalidMethod }

        // Chemin et query tels quels (deja encodes), sans re-encodage.
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SerializeError.illegalCharacter
        }
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { target += "?" + query }
        try check(target, allowingSpace: false)

        var text = "\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
        for (name, value) in headers {
            try check(name, allowingSpace: false)
            try check(value, allowingSpace: true)
            guard !name.isEmpty, !name.contains(":") else { throw SerializeError.illegalCharacter }
            if reserved.contains(name.lowercased()) { continue }
            text += "\(name): \(value)\r\n"
        }
        if let bodyLength {
            text += "Content-Length: \(bodyLength)\r\n"
        } else if bodyMethods.contains(method) {
            text += "Content-Length: 0\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }

    private static func check(_ value: String, allowingSpace: Bool) throws {
        for scalar in value.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\0" { throw SerializeError.illegalCharacter }
            if !allowingSpace && (scalar == " " || scalar == "\t") { throw SerializeError.illegalCharacter }
        }
    }
}
