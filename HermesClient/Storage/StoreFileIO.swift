import Foundation
import os

/// Lecture tolerante et ecriture asynchrone des fichiers JSON de l'historique.

/// Resultat de la lecture d'un fichier de liste.
struct StoreLoad<T> {
    enum Status: Equatable {
        /// Fichier absent : premier lancement, rien a proteger.
        case missing
        /// Fichier lu ; `lost` elements illisibles ont ete ignores.
        case read(lost: Int)
        /// Fichier present mais illisible (donnees protegees avant le premier deverrouillage, E/S).
        case unreadable
        /// Fichier lu mais ce n'est pas une liste decodable.
        case corrupt
    }

    var items: [T]
    var status: Status
}

enum StoreFileIO {
    static let logger = Logger(subsystem: "com.attilakrb.hermesclient", category: "stockage")

    /// Element decode sans faire echouer la liste entiere.
    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(T.self)
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> StoreLoad<T> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let missing = (error as NSError).domain == NSCocoaErrorDomain
                && (error as NSError).code == NSFileReadNoSuchFileError
            if missing || !FileManager.default.fileExists(atPath: url.path) {
                return StoreLoad(items: [], status: .missing)
            }
            logger.error("lecture impossible de \(url.lastPathComponent, privacy: .public) : \(error.localizedDescription, privacy: .public)")
            return StoreLoad(items: [], status: .unreadable)
        }
        guard let entries = try? JSONDecoder().decode([Lossy<T>].self, from: data) else {
            return StoreLoad(items: [], status: .corrupt)
        }
        let items = entries.compactMap(\.value)
        return StoreLoad(items: items, status: .read(lost: entries.count - items.count))
    }

    /// Exclut le fichier des sauvegardes iCloud/iTunes : l'historique reste sur l'appareil
    /// (il peut etre volumineux et contient des echanges prives). Sans effet si le fichier n'existe pas.
    @discardableResult
    static func excludeFromBackup(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try target.setResourceValues(values)
            return true
        } catch {
            logger.error("exclusion des sauvegardes impossible pour \(url.lastPathComponent, privacy: .public) : \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Nombre de copies `corrupt-*` conservees par fichier.
    static let keptCorruptCopies = 3

    /// Supprime les copies `<nom>.corrupt-*.json` au-dela des plus recentes (l'horodatage du nom
    /// se trie dans l'ordre chronologique).
    static func purgeCorruptCopies(of url: URL, keeping keep: Int = keptCorruptCopies) {
        let base = url.deletingPathExtension().lastPathComponent
        let directory = url.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let copies = names.filter { $0.hasPrefix("\(base).corrupt-") && $0.hasSuffix(".json") }.sorted()
        for name in copies.dropLast(max(0, keep)) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// Copie le fichier en `<nom>.corrupt-<horodatage>.json` a cote de l'original ; renvoie la copie.
    @discardableResult
    static func backUpCorrupt(_ url: URL, now: Date = Date()) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = url.deletingPathExtension().lastPathComponent
        let stamp = formatter.string(from: now)
        var target = url.deletingLastPathComponent().appendingPathComponent("\(base).corrupt-\(stamp).json")
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = url.deletingLastPathComponent().appendingPathComponent("\(base).corrupt-\(stamp)-\(n).json")
            n += 1
        }
        do {
            try FileManager.default.copyItem(at: url, to: target)
            logger.error("copie de sauvegarde : \(target.lastPathComponent, privacy: .public)")
            excludeFromBackup(target)
            purgeCorruptCopies(of: url)
            return target
        } catch {
            logger.error("copie de sauvegarde impossible : \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// Ecrit un fichier JSON hors du thread principal : file seriale, ecritures coalescees (seule la
/// derniere valeur demandee est encodee et ecrite), toujours atomiques et protegees.
final class StoreFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "hermes.store.writer", qos: .utility)
    private let lock = NSLock()
    private var pending: (@Sendable () throws -> Data)?
    private var scheduled = false
    private var error: Error?
    private let url: URL

    private static let registryLock = NSLock()
    private static var registry: [String: StoreFileWriter] = [:]

    /// Un seul ecrivain par fichier : un second magasin sur le meme fichier attend les ecritures en cours.
    static func writer(for url: URL) -> StoreFileWriter {
        registryLock.lock(); defer { registryLock.unlock() }
        if let existing = registry[url.path] { return existing }
        let writer = StoreFileWriter(url: url)
        registry[url.path] = writer
        return writer
    }

    private init(url: URL) { self.url = url }

    /// Derniere erreur d'ecriture ; nil si la derniere ecriture a reussi.
    var lastError: Error? {
        lock.lock(); defer { lock.unlock() }
        return error
    }

    /// Demande l'ecriture de la valeur produite par `encode` (appele sur la file d'ecriture).
    /// `completion` est appelee apres chaque ecriture effective, depuis la file d'ecriture.
    func enqueue(_ encode: @escaping @Sendable () throws -> Data, completion: (@Sendable (Error?) -> Void)? = nil) {
        lock.lock()
        pending = encode
        let needsSchedule = !scheduled
        scheduled = true
        lock.unlock()
        guard needsSchedule else { return }
        queue.async { [self] in
            lock.lock()
            let job = pending
            pending = nil
            scheduled = false
            lock.unlock()
            guard let job else { return }
            var failure: Error?
            do {
                let data = try job()
                // completeUntilFirstUserAuthentication : l'app doit pouvoir ecrire en arriere-plan,
                // ecran verrouille, quand une execution se termine.
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                // L'ecriture atomique remplace le fichier : l'exclusion des sauvegardes est a reposer.
                StoreFileIO.excludeFromBackup(url)
            } catch {
                failure = error
                StoreFileIO.logger.error("echec de sauvegarde de \(self.url.lastPathComponent, privacy: .public) : \(error.localizedDescription, privacy: .public)")
            }
            lock.lock(); self.error = failure; lock.unlock()
            completion?(failure)
        }
    }

    /// Bloque jusqu'a la fin des ecritures demandees (passage en arriere-plan, tests).
    func flush() {
        queue.sync {}
    }
}
