import Foundation

/// Un evenement Server-Sent Events complet (dispatche sur une ligne vide).
struct SSEEvent: Equatable {
    var event: String?
    var data: String
    var id: String?
}

/// Decoupe un flux d'octets en lignes, sans perdre les lignes vides.
///
/// `URLSession.AsyncBytes.lines` ignore les lignes vides, or SSE s'en sert
/// comme separateur d'evenements : on fait donc notre propre decoupage.
struct LineBuffer {
    private var buffer: [UInt8] = []

    /// Ajoute un octet. Renvoie une ligne complete (sans le `\n`) quand elle se termine.
    mutating func append(_ byte: UInt8) -> String? {
        if byte == 0x0A {
            let line = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll(keepingCapacity: true)
            return line
        }
        buffer.append(byte)
        return nil
    }

    /// Renvoie le reste non termine par `\n`, s'il existe.
    mutating func flush() -> String? {
        guard !buffer.isEmpty else { return nil }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        return line
    }
}

/// Parseur SSE ligne par ligne, conforme a la spec WHATWG pour les champs utilises.
struct SSEParser {
    private var eventName: String?
    private var dataLines: [String] = []
    private var lastId: String?

    /// Traite une ligne. Renvoie un evenement quand une ligne vide le termine.
    mutating func parse(line rawLine: String) -> SSEEvent? {
        var line = rawLine
        if line.hasSuffix("\r") { line.removeLast() }

        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil } // commentaire / keep-alive

        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") { value.removeFirst() }
        } else {
            field = line
            value = ""
        }

        switch field {
        case "event": eventName = value
        case "data": dataLines.append(value)
        case "id": lastId = value
        default: break
        }
        return nil
    }

    /// A appeler en fin de flux pour emettre un evenement non termine.
    mutating func finish() -> SSEEvent? {
        dispatch()
    }

    private mutating func dispatch() -> SSEEvent? {
        defer {
            eventName = nil
            dataLines = []
        }
        guard !dataLines.isEmpty else { return nil }
        return SSEEvent(event: eventName, data: dataLines.joined(separator: "\n"), id: lastId)
    }
}
