import SwiftUI
import UIKit

/// Bloc Markdown reconnu dans une reponse de l'agent.
enum MarkdownBlock: Equatable {
    /// Alignement d'une colonne de tableau (`:--`, `:-:`, `--:`).
    enum ColumnAlignment: Equatable { case leading, center, trailing }

    case paragraph(String)
    case heading(level: Int, text: String)
    /// Element de liste : `level` = profondeur d'indentation, `marker` = `•`, `1.` ou case a cocher (`☐` / `☑`).
    case listItem(level: Int, marker: String, text: String)
    case code(language: String?, code: String)
    /// Citation `> …` (lignes jointes par un retour a la ligne).
    case quote(String)
    /// Filet `---`, `***` ou `___`.
    case rule
    /// Tableau a la GitHub : en-tete, alignements, lignes completees a la largeur de l'en-tete.
    case table(header: [String], alignments: [ColumnAlignment], rows: [[String]])

    /// Decoupe en blocs : blocs de code ```, titres #, listes, citations >, filets, tableaux |,
    /// paragraphes separes par une ligne vide.
    /// Un bloc de code non ferme (reponse en cours de streaming) est rendu tel quel.
    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var code: [String]?
        var fence: (char: Character, count: Int) = ("`", 3)
        var language: String?
        // Element de liste en cours : ses lignes de continuation s'accumulent dans un tableau (pas de concatenation quadratique).
        var item: (level: Int, marker: String, lines: [String])?

        func flushItem() {
            if let current = item {
                blocks.append(.listItem(level: current.level, marker: current.marker, text: current.lines.joined(separator: "\n")))
            }
            item = nil
        }
        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                flushItem()
                blocks.append(.paragraph(joined))
            }
            paragraph = []
        }
        func flushQuote() {
            if !quote.isEmpty {
                flushItem()
                blocks.append(.quote(quote.joined(separator: "\n")))
            }
            quote = []
        }
        func emit(_ block: MarkdownBlock) {
            flushItem()
            blocks.append(block)
        }

        // CRLF et CR seuls deviennent des retours a la ligne simples.
        let normalized = text.utf8.contains(13) ? Self.normalizeNewlines(text) : text
        let lines = normalized.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if code != nil {
                if isClosingFence(trimmed, char: fence.char, count: fence.count) {
                    emit(.code(language: language, code: (code ?? []).joined(separator: "\n")))
                    code = nil
                    language = nil
                } else {
                    code?.append(line)
                }
                continue
            }
            if let opening = fenceOpening(trimmed) {
                flushQuote()
                flushParagraph()
                fence = (opening.char, opening.count)
                language = opening.language
                code = []
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                quote.append(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
                continue
            }
            flushQuote()

            if trimmed.isEmpty {
                flushParagraph()
            } else if isRule(trimmed) {
                flushParagraph()
                emit(.rule)
            } else if trimmed.contains("|"), index < lines.count,
                      let alignments = tableAlignments(lines[index]),
                      case let header = tableCells(trimmed), header.count == alignments.count {
                flushParagraph()
                var rows: [[String]] = []
                index += 1
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !row.isEmpty, row.contains("|") else { break }
                    var cells = tableCells(row)
                    if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                    rows.append(Array(cells.prefix(header.count)))
                    index += 1
                }
                emit(.table(header: header, alignments: alignments, rows: rows))
            } else if let heading = heading(trimmed) {
                flushParagraph()
                emit(heading)
            } else if let parsed = listItem(line), case let .listItem(level, marker, content) = parsed {
                flushParagraph()
                flushItem()
                item = (level, marker, [content])
            } else if item != nil, paragraph.isEmpty, line.hasPrefix(" ") {
                // Ligne de continuation indentee : rattachee a l'element precedent.
                item?.lines.append(trimmed)
            } else {
                paragraph.append(line)
            }
        }

        flushQuote()
        if let lines = code {
            emit(.code(language: language, code: lines.joined(separator: "\n")))
        }
        flushParagraph()
        flushItem()
        return blocks
    }

    /// `\r\n` et `\r` seuls deviennent `\n` (travaille sur les scalaires : `\r\n` est un seul Character en Swift).
    static func normalizeNewlines(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\r" {
                scalars.append("\n")
                previousWasCR = true
            } else {
                if !(scalar == "\n" && previousWasCR) { scalars.append(scalar) }
                previousWasCR = false
            }
        }
        return String(scalars)
    }

    /// Longueur maximale du tag de langage d'un bloc de code.
    static let maxLanguageLength = 32
    /// Niveau d'imbrication maximal d'une liste.
    static let maxListLevel = 6

    /// Ouverture de bloc : 3+ accents graves ou 3+ tildes, puis un tag de langage eventuel.
    /// Avec des accents graves, un texte contenant lui-meme un accent grave (` ```code``` `) n'ouvre rien.
    private static func fenceOpening(_ trimmed: String) -> (char: Character, count: Int, language: String?)? {
        guard let char = trimmed.first, char == "`" || char == "~" else { return nil }
        let count = trimmed.prefix { $0 == char }.count
        guard count >= 3 else { return nil }
        let info = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if char == "`", info.contains("`") { return nil }
        let tag = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map { String($0.prefix(maxLanguageLength)) }
        return (char, count, tag)
    }

    /// Cloture : meme caractere, au moins autant que l'ouverture, rien d'autre sur la ligne.
    private static func isClosingFence(_ trimmed: String, char: Character, count: Int) -> Bool {
        guard trimmed.count >= count else { return false }
        return trimmed.allSatisfy { $0 == char }
    }

    /// `---`, `***`, `___` (au moins trois, eventuellement espaces).
    private static func isRule(_ line: String) -> Bool {
        let compact = line.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    /// Cellules d'une ligne de tableau (barres exterieures facultatives, `\|` = barre litterale).
    static func tableCells(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in line {
            if escaped {
                current.append(character == "|" ? "|" : "\\\(character)")
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)
        var trimmed = cells.map { $0.trimmingCharacters(in: .whitespaces) }
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("|"), trimmed.first == "" { trimmed.removeFirst() }
        if line.trimmingCharacters(in: .whitespaces).hasSuffix("|"), !line.hasSuffix("\\|"), trimmed.last == "" {
            trimmed.removeLast()
        }
        return trimmed
    }

    /// Alignements d'une ligne de separation `| --- | :-: |`, ou nil si la ligne n'en est pas une.
    private static func tableAlignments(_ line: String) -> [ColumnAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.hasPrefix(":") else { return nil }
        let cells = tableCells(trimmed)
        guard !cells.isEmpty else { return nil }
        var result: [ColumnAlignment] = []
        for cell in cells {
            let core = cell.drop { $0 == ":" }.reversed().drop { $0 == ":" }
            guard core.count >= 1, core.allSatisfy({ $0 == "-" }) else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): result.append(.center)
            case (false, true): result.append(.trailing)
            default: result.append(.leading)
            }
        }
        return result
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        return .heading(level: hashes, text: rest.trimmingCharacters(in: .whitespaces))
    }

    /// `- item`, `* item`, `+ item` (puce) et `1. item` / `1) item` (numerote).
    /// Deux espaces d'indentation = un niveau.
    private static func listItem(_ line: String) -> MarkdownBlock? {
        let indent = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(indent)
        let level = min(indent / 2, maxListLevel)
        if let first = rest.first, "-*+".contains(first), rest.dropFirst().first == " " {
            var text = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
            var marker = "•"
            // Liste de taches : `- [ ] a faire`, `- [x] fait`.
            for (prefix, symbol) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where text.hasPrefix(prefix) {
                marker = symbol
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            return text.isEmpty ? nil : .listItem(level: level, marker: marker, text: text)
        }
        let digits = rest.prefix { $0.isNumber }
        guard (1...3).contains(digits.count) else { return nil }
        let after = rest.dropFirst(digits.count)
        guard let sep = after.first, sep == "." || sep == ")", after.dropFirst().first == " " else { return nil }
        let text = after.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : .listItem(level: level, marker: digits + ".", text: text)
    }
}

/// Cache du decoupage : un meme texte (re-evaluation du `body`, defilement) n'est jamais re-parse.
enum MarkdownParseCache {
    private final class Entry { let blocks: [MarkdownBlock]; init(_ blocks: [MarkdownBlock]) { self.blocks = blocks } }
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 64
        cache.totalCostLimit = 8_000_000
        return cache
    }()

    static func blocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let hit = cache.object(forKey: key) { return hit.blocks }
        let blocks = MarkdownBlock.parse(text)
        cache.setObject(Entry(blocks), forKey: key, cost: text.utf8.count)
        return blocks
    }
}

/// Rendu Markdown des reponses : titres, listes, blocs de code et mise en forme en ligne.
struct MarkdownText: View {
    let text: String

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownParseCache.blocks(for: text).enumerated()), id: \.offset) { _, block in
                switch block {
                case let .paragraph(content):
                    Text(Self.inline(content)).textRole(.body).foregroundStyle(Theme.ink).lineSpacing(5)
                case let .heading(level, content):
                    // Le code en ligne d'un titre garde la police du titre : en chasse fixe et gras, il ecrase la ligne.
                    Text(Self.inline(content, monospacedCode: false))
                        .font(Self.headingFont(level))
                        .foregroundStyle(Theme.ink)
                        .padding(.top, level <= 2 ? 8 : 4)
                        .accessibilityAddTraits(.isHeader)
                case let .listItem(level, marker, content):
                    MarkdownListItemView(level: level, marker: marker, content: content)
                case let .code(language, code):
                    CodeBlockView(language: language, code: code)
                case let .quote(content):
                    HStack(alignment: .top, spacing: 10) {
                        Rectangle().fill(Theme.stroke).frame(width: 3)
                        Text(Self.inline(content))
                            .textRole(.body)
                            .lineSpacing(5)
                            .foregroundStyle(Theme.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                case .rule:
                    Rule().padding(.vertical, 4)
                case let .table(header, alignments, rows):
                    MarkdownTableView(header: header, alignments: alignments, rows: rows)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tint(Theme.brandInk)
        .textSelection(.enabled)
    }

    /// Police par niveau de titre (differenciee par la taille et la graisse, jamais par la couleur seule).
    static func headingFont(_ level: Int) -> Font {
        // Mona Sans appuyee (jamais Oswald dans le corps), a l'echelle du texte dynamique.
        let (size, weight, style): (CGFloat, CGFloat, UIFont.TextStyle) = switch level {
        case ...1: (24, 700, .title2)
        case 2: (20, 660, .title3)
        case 3: (17, 640, .headline)
        case 4: (16, 640, .body)
        case 5: (14, 640, .footnote)
        default: (14, 560, .footnote)
        }
        let scaled = UIFontMetrics(forTextStyle: style).scaledValue(for: size)
        return Font(Typeface.sans.uiFont(size: scaled, weight: weight))
    }

    /// Markdown en ligne (gras, italique, barre, code, liens) en gardant les retours a la ligne.
    /// Liens : seuls `https` (et `http` vers `trustedHost`) restent actifs ; les images deviennent un lien texte
    /// (jamais de chargement distant) ; les adresses nues deviennent des liens ; un texte de lien qui ressemble
    /// a une autre adresse que la cible affiche la cible.
    static func inline(_ text: String, monospacedCode: Bool = true,
                       trustedHost: String? = SafeLink.trustedHost) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var result = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        for run in result.runs {
            let intent = run.inlinePresentationIntent
            if !monospacedCode, let intent, intent.contains(.code) {
                result[run.range].inlinePresentationIntent = intent.subtracting(.code)
            }
            if monospacedCode, let intent, intent.contains(.code) {
                result[run.range].backgroundColor = Theme.layer(8)
            }
            if let intent, intent.contains(.strikethrough) {
                result[run.range].strikethroughStyle = .single
            }
            // Image Markdown : lien texte vers la source, rien n'est charge.
            if let image = run.imageURL {
                result[run.range].imageURL = nil
                result[run.range].link = image
            }
        }
        link(autodetecting: &result)
        return sanitizeLinks(result, trustedHost: trustedHost)
    }

    /// Transforme les adresses `https://…` nues en liens.
    private static func link(autodetecting result: inout AttributedString) {
        let plain = String(result.characters)
        guard plain.contains("http") else { return }
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>"]+"#) else { return }
        let range = NSRange(plain.startIndex..., in: plain)
        for match in regex.matches(in: plain, range: range) {
            guard var r = Range(match.range, in: plain) else { continue }
            // Ponctuation de fin de phrase exclue.
            while let last = plain[r].last, ".,;:!?)]}'’”".contains(last) { r = r.lowerBound..<plain.index(before: r.upperBound) }
            guard r.lowerBound < r.upperBound,
                  let lower = AttributedString.Index(r.lowerBound, within: result),
                  let upper = AttributedString.Index(r.upperBound, within: result),
                  result[lower..<upper].runs.allSatisfy({ $0.link == nil }),
                  let url = URL(string: String(plain[r]))
            else { continue }
            result[lower..<upper].link = url
        }
    }

    /// Retire les liens non autorises ; ajoute la cible apres un texte de lien qui annonce une autre adresse.
    static func sanitizeLinks(_ input: AttributedString, trustedHost: String?) -> AttributedString {
        var output = AttributedString()
        for run in input.runs {
            var piece = AttributedString(input[run.range])
            if let url = run.link {
                if SafeLink.isAllowed(url, trustedHost: trustedHost) {
                    output.append(piece)
                    let shown = String(piece.characters)
                    if let announced = SafeLink.hostLookedLike(shown), let target = url.host?.lowercased(),
                       announced != target, announced.replacingOccurrences(of: "www.", with: "") != target.replacingOccurrences(of: "www.", with: "") {
                        var note = AttributedString(" (\(SafeLink.displayHost(url)))")
                        note.inlinePresentationIntent = .code
                        output.append(note)
                    }
                    continue
                }
                piece.link = nil
            }
            output.append(piece)
        }
        return output
    }
}

private struct MarkdownListItemView: View {
    let level: Int
    let marker: String
    let content: String
    @ScaledMetric private var markerWidth: CGFloat = 22
    @ScaledMetric private var indent: CGFloat = 18

    var body: some View {
        // Retrait suspendu : les lignes suivantes s'alignent sur le texte, pas sous la puce.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker)
                .textRole(.body)
                .monospacedDigit()
                .foregroundStyle(Theme.inkSecondary)
                .frame(minWidth: markerWidth, alignment: .trailing)
            Text(MarkdownText.inline(content))
                .textRole(.body)
                .foregroundStyle(Theme.ink)
                .lineSpacing(5)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(level) * indent)
    }
}

private struct CodeBlockView: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code")
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.inkTertiary)
                Spacer()
                Button(copied ? "Copié" : "Copier") {
                    Pasteboard.copy(code)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                }
                .textRole(.metaStrong)
                .foregroundStyle(Theme.brandInk)
                .frame(minHeight: 44)
                .sensoryFeedback(.success, trigger: copied) { _, new in new }
            }
            .padding(.horizontal, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                TruncatedMonoText(text: code, font: .system(size: 14, weight: .regular, design: .monospaced))
                    .padding(14)
            }
        }
        .background(Theme.card, in: .rect(cornerRadius: Theme.Radius.control))
        .clipShape(.rect(cornerRadius: Theme.Radius.control))
    }
}

/// Tableau Markdown : colonnes alignees, filets fins, defilement horizontal s'il deborde.
private struct MarkdownTableView: View {
    let header: [String]
    let alignments: [MarkdownBlock.ColumnAlignment]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { column, cell in
                        Text(MarkdownText.inline(cell, monospacedCode: false))
                            .textRole(.uiStrong)
                            .foregroundStyle(Theme.ink)
                            .gridColumnAlignment(horizontal(column))
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                Rule().gridCellUnsizedAxes(.horizontal).gridCellColumns(max(header.count, 1))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(MarkdownText.inline(cell))
                                .textRole(.ui)
                                .monospacedDigit()
                                .foregroundStyle(Theme.ink)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func horizontal(_ column: Int) -> HorizontalAlignment {
        switch alignments.indices.contains(column) ? alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
