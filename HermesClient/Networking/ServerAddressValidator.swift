import Foundation

/// Validation de l'Adresse du serveur (champ « Adresse » des Reglages et du premier lancement).
///
/// Fonction pure : aucun reseau, aucune ecriture, aucun journal. INVARIANT : aucun message ni
/// aucune valeur de retour de categorie ne reprend la saisie (la seule chaine derivee de la saisie
/// est `normalized`, renvoyee a l'appelant pour stockage, jamais journalisee).
enum ServerAddressValidator {
    /// Categories de refus : un message fixe par categorie.
    enum Refusal: Equatable, CaseIterable {
        case empty, notASCII, malformed, scheme, userInfo, port, path, query, fragment
        case ipv4, ipv6, shortName, local
        /// Adresse `hermes-iroh://` dont l'identifiant n'est pas 64 caracteres hexadecimaux.
        case irohID

        var message: String {
            switch self {
            case .empty: "Renseigne l'adresse HTTPS complète de ton Mac, ou appaire l'iPhone avec lui."
            case .notASCII: "L'adresse ne doit contenir que des caractères ASCII (utilise la forme xn-- pour un nom accentué)."
            case .malformed: "L'adresse n'est pas un nom de machine valide."
            case .scheme: "L'adresse doit commencer par https:// (le http non chiffré est refusé)."
            case .userInfo: "L'adresse ne doit pas contenir d'identifiant (« nom@ »)."
            case .port: "L'adresse ne doit pas contenir de port : il est ajouté automatiquement."
            case .path: "L'adresse ne doit pas contenir de chemin, pas même une barre oblique finale."
            case .query: "L'adresse ne doit pas contenir de paramètres (« ? »)."
            case .fragment: "L'adresse ne doit pas contenir de fragment (« # »)."
            case .ipv4: "Une adresse IPv4 n'est pas acceptée : utilise le nom de domaine de ton Mac."
            case .ipv6: "Une adresse IPv6 n'est pas acceptée : utilise le nom de domaine de ton Mac."
            case .shortName: "Utilise le nom complet avec ses points (ex. mon-mac.tailnet.ts.net), pas un nom court."
            case .local: "localhost n'est accepté que dans les builds de développement."
            case .irohID: "L'identifiant du Mac doit faire 64 caractères hexadécimaux (hermes-iroh://…)."
            }
        }
    }

    enum Warning: Equatable {
        case notTailscale

        var message: String {
            "Cette adresse ne se termine pas par .ts.net : vérifie qu'il s'agit bien de ton Mac (le domaine d'un Tailscale par exemple se termine par .ts.net)."
        }
    }

    enum Result: Equatable {
        case ok(normalized: String)
        case warning(normalized: String, Warning)
        case refused(Refusal)

        var normalized: String? {
            switch self {
            case let .ok(value), let .warning(value, _): value
            case .refused: nil
            }
        }

        var refusal: Refusal? {
            if case let .refused(reason) = self { reason } else { nil }
        }
    }

    /// localhost / 127.0.0.1 : acceptes seulement dans les builds DEBUG (indicateur injectable en test).
    static var allowsLocalByDefault: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static func validate(_ raw: String, allowLocal: Bool = allowsLocalByDefault) -> Result {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .refused(.empty) }
        guard value.unicodeScalars.allSatisfy({ $0.isASCII }) else { return .refused(.notASCII) }
        guard value.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else { return .refused(.malformed) }

        // Adresse iroh : `hermes-iroh://<64 hexa>`, rien d'autre. Aucune verification reseau.
        if let iroh = IrohAddress.validate(value) {
            switch iroh {
            case let .success(normalized): return .ok(normalized: normalized)
            case let .failure(failure):
                switch failure {
                case .userInfo: return .refused(.userInfo)
                case .port: return .refused(.port)
                case .path: return .refused(.path)
                case .query: return .refused(.query)
                case .fragment: return .refused(.fragment)
                case .malformedID: return .refused(.irohID)
                }
            }
        }

        var rest = Substring(value)
        if let range = rest.range(of: "://") {
            guard rest[..<range.lowerBound].lowercased() == "https" else { return .refused(.scheme) }
            rest = rest[range.upperBound...]
        }

        let authorityEnd = rest.firstIndex(where: { "/?#".contains($0) }) ?? rest.endIndex
        let authority = rest[..<authorityEnd]
        if authorityEnd < rest.endIndex {
            switch rest[authorityEnd] {
            case "/": return .refused(.path)
            case "?": return .refused(.query)
            default: return .refused(.fragment)
            }
        }
        if authority.contains("@") { return .refused(.userInfo) }
        if authority.hasPrefix("[") { return .refused(.ipv6) }
        if authority.contains(":") { return .refused(.port) }

        var host = authority.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return .refused(.malformed) }

        if host == "localhost" || host == "127.0.0.1" {
            return allowLocal ? .ok(normalized: "https://" + host) : .refused(.local)
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if let last = labels.last, isNumericLabel(last) { return .refused(.ipv4) }
        guard labels.count >= 2 else { return .refused(.shortName) }
        guard host.count <= 253, labels.allSatisfy(isValidLabel) else { return .refused(.malformed) }

        let normalized = "https://" + host
        return host.hasSuffix(".ts.net") ? .ok(normalized: normalized) : .warning(normalized: normalized, .notTailscale)
    }

    /// Dernier segment numerique (decimal ou 0x…) : forme IPv4 (« 1.2.3.4 », « 127.1 », « 2130706433 »).
    private static func isNumericLabel(_ label: Substring) -> Bool {
        if label.allSatisfy({ $0.isASCII && $0.isNumber }) && !label.isEmpty { return true }
        if label.hasPrefix("0x") { return label.dropFirst(2).allSatisfy(\.isHexDigit) }
        return false
    }

    private static func isValidLabel(_ label: Substring) -> Bool {
        guard (1...63).contains(label.count), label.first != "-", label.last != "-" else { return false }
        return label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}

/// Format du jeton de gestion `hmc_…`. Le motif vient de `contracts/hmc-token.regex` (corps sans
/// ancres, une ligne) ; le proxy l'ancre par `\A…\Z` (`TOKEN_RX`). Les tests croisent les deux.
enum ManagementTokenFormat {
    static let pattern = #"hmc_([0-9a-f]{8})_([A-Za-z0-9_-]{43})"#
    private static let regex = try! Regex(pattern)

    /// Validateur BRUT : aucun nettoyage (« valide + \n » est refuse, comme cote proxy).
    static func isValid(_ value: String) -> Bool {
        value.wholeMatch(of: regex) != nil
    }

    /// Nettoyage du champ « Jeton » seulement : espaces et retours a la ligne, au bord comme a l'interieur.
    static func sanitized(_ value: String) -> String {
        String(value.unicodeScalars.filter { !$0.properties.isWhitespace })
    }

    static let invalidMessage = "Format de jeton invalide : il commence par hmc_ et ne contient ni espace ni retour à la ligne."
}

enum ManagementTokenError: LocalizedError, Equatable {
    case invalidFormat
    var errorDescription: String? { ManagementTokenFormat.invalidMessage }
}
