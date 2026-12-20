import Foundation

/// Projet : regroupe des taches et, si un dossier du Mac est indique, y fait travailler l'agent.
struct Project: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var name: String
    /// Dossier de travail sur le Mac (facultatif), ex. `/Users/alice/Documents/Alpha`.
    var path: String?
    var createdAt = Date()

    /// Dossier nettoye, nil s'il est vide.
    var folder: String? {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Consigne envoyee a l'agent avec chaque demande d'une tache du projet.
    /// Le dossier part aussi en `cwd` de `POST /v1/runs` ; la consigne couvre un Mac qui l'ignore.
    var instructions: String {
        var text = "Cette tâche fait partie du projet « \(name) »."
        if let folder {
            text += " Dossier de travail sur le Mac : \(folder). "
                + "Place-toi dans ce dossier (cd) avant toute commande, lecture ou écriture de fichier, "
                + "sauf si la demande vise explicitement un autre emplacement."
        }
        return text
    }

    /// Nom affiche pour un dossier : son dernier composant.
    static func suggestedName(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}
