import Foundation

/// Export d'une conversation en Markdown (fichier partageable et apercu QuickLook).
/// Le gateway :8642 n'a pas de route d'export : le document est compose ici a partir du fil deja charge.
enum ConversationExport {
    static func markdown(title: String, messages: [ChatMessage], includeTools: Bool = true,
                         exportedAt: Date = Date()) -> String {
        var out = "# \(title)\n\n_Exporté depuis Hermes le \(exportedAt.formatted(date: .abbreviated, time: .shortened))_\n"
        for message in messages {
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch message.role {
            case .user:
                out += "\n## Vous\n\n\(text)\n"
            case .assistant:
                out += "\n## Hermes\n\n"
                if !text.isEmpty { out += "\(text)\n" }
                if let error = message.errorText { out += "\n> \(error)\n" }
                if includeTools, !message.tools.isEmpty {
                    out += "\n**Outils** (\(message.tools.count))\n"
                    for tool in message.tools { out += "\n" + toolBlock(tool) }
                }
            }
        }
        return out
    }

    private static func toolBlock(_ tool: ToolActivity) -> String {
        var block = "- `\(tool.tool)`"
        if let detail = tool.detail, !detail.isEmpty { block += " — \(TaskFormat.toolDetail(detail))" }
        block += "\n"
        if let arguments = tool.arguments { block += fenced(arguments, language: "json") }
        if let result = tool.result { block += fenced(result, language: "") }
        return block
    }

    /// Bloc de code indente sous la puce ; la cloture s'allonge si le texte contient deja des ```.
    private static func fenced(_ text: String, language: String) -> String {
        var fence = "```"
        while text.contains(fence) { fence += "`" }
        let body = text.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n")
        return "  \(fence)\(language)\n\(body)\n  \(fence)\n"
    }

    /// Nom de fichier sur : sans separateurs ni caracteres reserves, borne en longueur.
    static func fileName(for title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleaned = title.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        let base = cleaned.isEmpty ? "Conversation" : String(cleaned.prefix(60))
        return base + ".md"
    }

    static let folderPrefix = "hermes-export-"

    /// Ecrit le document dans un dossier temporaire propre a l'export et renvoie son URL.
    /// Les exports precedents encore presents sont supprimes ; le fichier est protege
    /// (`completeUntilFirstUserAuthentication`). L'appelant peut appeler `remove(_:)` apres usage.
    static func write(title: String, messages: [ChatMessage], directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        cleanUp(in: directory)
        let folder = directory.appendingPathComponent("\(folderPrefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let url = folder.appendingPathComponent(fileName(for: title))
        try Data(markdown(title: title, messages: messages).utf8)
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    /// Supprime le dossier d'export qui contient `url` (apres partage ou fermeture de l'apercu).
    static func remove(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(folderPrefix) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Supprime les dossiers `hermes-export-*` restants (a appeler au lancement). Renvoie leur nombre.
    @discardableResult
    static func cleanUp(in directory: URL = FileManager.default.temporaryDirectory) -> Int {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for item in items where item.lastPathComponent.hasPrefix(folderPrefix) {
            if (try? FileManager.default.removeItem(at: item)) != nil { removed += 1 }
        }
        return removed
    }
}
