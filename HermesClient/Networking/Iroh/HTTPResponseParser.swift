import Foundation

/// Analyseur incremental de reponse HTTP/1.1. PUR : aucun reseau, aucun iroh, aucun URLSession.
///
/// On lui donne les octets recus dans n'importe quel decoupage (`feed`), puis la fin du flux (`finish`).
/// Il rend des evenements : l'en-tete une fois complet, des morceaux de corps au fil de l'eau, la fin.
struct HTTPResponseParser {
    struct Head: Equatable {
        var status: Int
        var reason: String
        /// En-tetes dans l'ordre recu ; une meme cle peut revenir plusieurs fois.
        var headers: [(name: String, value: String)]

        static func == (lhs: Head, rhs: Head) -> Bool {
            lhs.status == rhs.status && lhs.reason == rhs.reason
                && lhs.headers.elementsEqual(rhs.headers) { $0.name == $1.name && $0.value == $1.value }
        }

        /// Valeurs d'un en-tete, sans tenir compte de la casse.
        func values(for name: String) -> [String] {
            headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
        }

        /// Premiere valeur d'un en-tete, sans tenir compte de la casse.
        func value(for name: String) -> String? { values(for: name).first }
    }

    enum Event: Equatable {
        case head(Head)
        case body(Data)
        case end
    }

    enum ParseError: Error, Equatable {
        case malformedStatusLine
        case malformedHeader
        case headerTooLarge
        case invalidContentLength
        case malformedChunk
        /// Le flux s'est arrete avant la fin annoncee par la reponse (ou avant la fin de l'en-tete).
        case truncated
    }

    /// Taille maximale de l'en-tete (ligne de statut comprise) : au-dela, la reponse est refusee.
    static let maxHeaderBytes = 64 * 1024

    private enum State {
        case head
        case fixedBody(remaining: Int)
        case chunkSize
        case chunkData(remaining: Int)
        case chunkDataEnd
        case trailers
        case untilClose
        case done
    }

    private var buffer = Data()
    private var state = State.head
    private let isHeadRequest: Bool

    /// `isHeadRequest` : la reponse a une requete HEAD n'a jamais de corps.
    init(isHeadRequest: Bool = false) {
        self.isHeadRequest = isHeadRequest
    }

    var isComplete: Bool {
        if case .done = state { return true }
        return false
    }

    mutating func feed(_ data: Data) throws -> [Event] {
        if case .done = state { return [] } // octets apres la fin : ignores
        buffer.append(data)
        var events: [Event] = []
        try advance(into: &events)
        return events
    }

    /// Fin du flux : valide pour un corps « jusqu'a la fermeture », erreur si la reponse est tronquee.
    mutating func finish() throws -> [Event] {
        switch state {
        case .done:
            return []
        case .untilClose:
            state = .done
            return [.end]
        default:
            throw ParseError.truncated
        }
    }

    // MARK: - Machine a etats

    private mutating func advance(into events: inout [Event]) throws {
        while true {
            switch state {
            case .done:
                buffer.removeAll()
                return

            case .head:
                guard let end = buffer.range(of: Self.headerEnd) else {
                    if buffer.count > Self.maxHeaderBytes { throw ParseError.headerTooLarge }
                    return
                }
                guard end.lowerBound - buffer.startIndex <= Self.maxHeaderBytes else { throw ParseError.headerTooLarge }
                let block = buffer[buffer.startIndex..<end.lowerBound]
                buffer = Data(buffer[end.upperBound...])
                let head = try Self.parseHead(block)
                if (100..<200).contains(head.status) { continue } // reponse informative : ignoree
                events.append(.head(head))
                try chooseBodyState(for: head, into: &events)

            case let .fixedBody(remaining):
                guard !buffer.isEmpty else { return }
                let count = min(remaining, buffer.count)
                events.append(.body(Data(buffer.prefix(count))))
                buffer = Data(buffer.dropFirst(count))
                if count == remaining {
                    state = .done
                    events.append(.end)
                } else {
                    state = .fixedBody(remaining: remaining - count)
                }

            case .chunkSize:
                guard let eol = buffer.range(of: Self.crlf) else {
                    if buffer.count > 1024 { throw ParseError.malformedChunk }
                    return
                }
                let line = String(decoding: buffer[buffer.startIndex..<eol.lowerBound], as: UTF8.self)
                buffer = Data(buffer[eol.upperBound...])
                let sizeText = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
                    .first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                guard !sizeText.isEmpty, sizeText.allSatisfy(\.isHexDigit), sizeText.count <= 15,
                      let size = Int(sizeText, radix: 16)
                else { throw ParseError.malformedChunk }
                state = size == 0 ? .trailers : .chunkData(remaining: size)

            case let .chunkData(remaining):
                guard !buffer.isEmpty else { return }
                let count = min(remaining, buffer.count)
                events.append(.body(Data(buffer.prefix(count))))
                buffer = Data(buffer.dropFirst(count))
                state = count == remaining ? .chunkDataEnd : .chunkData(remaining: remaining - count)

            case .chunkDataEnd:
                guard buffer.count >= 2 else { return }
                guard buffer.prefix(2).elementsEqual(Self.crlf) else { throw ParseError.malformedChunk }
                buffer = Data(buffer.dropFirst(2))
                state = .chunkSize

            case .trailers:
                // Lignes de queue eventuelles, puis une ligne vide.
                guard let eol = buffer.range(of: Self.crlf) else {
                    if buffer.count > Self.maxHeaderBytes { throw ParseError.headerTooLarge }
                    return
                }
                let isEmptyLine = eol.lowerBound == buffer.startIndex
                buffer = Data(buffer[eol.upperBound...])
                if isEmptyLine {
                    state = .done
                    events.append(.end)
                }

            case .untilClose:
                guard !buffer.isEmpty else { return }
                events.append(.body(buffer))
                buffer = Data()
                return
            }
        }
    }

    private mutating func chooseBodyState(for head: Head, into events: inout [Event]) throws {
        if isHeadRequest || head.status == 204 || head.status == 304 {
            state = .done
            events.append(.end)
            return
        }
        let encodings = head.values(for: "Transfer-Encoding").joined(separator: ",").lowercased()
        if encodings.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "chunked" }) {
            state = .chunkSize
            return
        }
        let lengths = head.values(for: "Content-Length")
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if !lengths.isEmpty {
            // Plusieurs valeurs : acceptees seulement si elles sont identiques.
            guard Set(lengths).count == 1, let text = lengths.first, !text.isEmpty,
                  text.allSatisfy({ $0.isASCII && $0.isNumber }), text.count <= 15, let length = Int(text)
            else { throw ParseError.invalidContentLength }
            if length == 0 {
                state = .done
                events.append(.end)
            } else {
                state = .fixedBody(remaining: length)
            }
            return
        }
        state = .untilClose
    }

    private static let crlf = Data("\r\n".utf8)
    private static let headerEnd = Data("\r\n\r\n".utf8)

    private static func parseHead(_ block: Data) throws -> Head {
        let text = String(decoding: block, as: UTF8.self)
        let lines = text.components(separatedBy: "\r\n")
        // « HTTP/1.1 200 OK » : la raison peut etre absente ou contenir des espaces.
        let parts = lines[0].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0].hasPrefix("HTTP/1."),
              parts[1].count == 3, parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let status = Int(parts[1])
        else { throw ParseError.malformedStatusLine }
        let reason = parts.count == 3 ? String(parts[2]) : ""

        var headers: [(name: String, value: String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw ParseError.malformedHeader }
            let name = String(line[..<colon])
            guard !name.contains(where: { $0 == " " || $0 == "\t" }) else { throw ParseError.malformedHeader }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers.append((name, value))
        }
        return Head(status: status, reason: reason, headers: headers)
    }
}
