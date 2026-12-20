import Foundation
import UIKit

/// Piece jointe d'une demande, telle que conservee dans la conversation (sans les octets).
struct ChatAttachment: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case image, file }
    var id = UUID()
    var filename: String
    var kind: Kind
    var size: Int
}

/// Piece jointe en attente d'envoi : octets en memoire, jamais sauvegardes.
struct PendingAttachment: Identifiable, Equatable {
    var id = UUID()
    var filename: String
    var kind: ChatAttachment.Kind
    var mimeType: String
    var data: Data

    var info: ChatAttachment { ChatAttachment(id: id, filename: filename, kind: kind, size: data.count) }
}

enum AttachmentError: LocalizedError, Equatable {
    case unreadableImage
    case tooLarge
    case tooMany
    /// Ni image ni texte UTF-8 : le serveur n'accepte que ces deux types dans un message.
    case notText
    /// Le message final (demande + fichiers) dépasse ce que le serveur conserve.
    case messageTooLong

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "Image illisible."
        case .tooLarge: "Pièce jointe trop volumineuse."
        case .tooMany: "Trop de pièces jointes (\(AttachmentPreparer.maxCount) maximum)."
        case .notText: "Ce fichier n’est pas du texte : le serveur n’accepte dans un message que des images et des fichiers texte (UTF-8). Joins une image ou un fichier texte."
        case .messageTooLong: "La demande avec ses fichiers dépasse \(AttachmentPreparer.maxMessageCharacters) caractères, la limite du serveur : retire un fichier ou raccourcis la demande."
        }
    }
}

/// Prepare les pieces jointes pour `/v1/runs` (ADR-0001 : images <= 2048 px et 4 Mo en `data:` URL).
enum AttachmentPreparer {
    static let maxImageSide: CGFloat = 2048
    static let maxImageBytes = 4 * 1024 * 1024
    static let maxCount = 6
    /// Le serveur tronque en silence tout texte de plus de 65 536 caractères (`MAX_NORMALIZED_TEXT_LENGTH`) :
    /// un fichier texte reste donc bien en dessous, et le message complet est vérifié avant l'envoi.
    static let maxMessageCharacters = 65_536
    static let maxTextFileBytes = 48 * 1024

    /// Reduit et recompresse en JPEG jusqu'a tenir dans les plafonds.
    static func prepareImage(_ data: Data, filename: String = "image.jpg") throws -> PendingAttachment {
        guard var image = UIImage(data: data) else { throw AttachmentError.unreadableImage }
        // `scale` = 1 : les dimensions sont des pixels (pas des points).
        image = resized(image, maxSide: maxImageSide)
        for _ in 0..<8 {
            for quality in [0.85, 0.7, 0.5, 0.3] as [CGFloat] {
                if let jpeg = image.jpegData(compressionQuality: quality), jpeg.count <= maxImageBytes {
                    return PendingAttachment(filename: jpegName(filename), kind: .image, mimeType: "image/jpeg", data: jpeg)
                }
            }
            image = resized(image, maxSide: max(image.size.width, image.size.height) * 0.75)
        }
        throw AttachmentError.tooLarge
    }

    /// Encodage JPEG hors du thread principal (decodage, redimensionnement et compressions sont lourds).
    static func prepareImageAsync(_ data: Data, filename: String = "image.jpg") async throws -> PendingAttachment {
        try await Task.detached(priority: .userInitiated) {
            try prepareImage(data, filename: filename)
        }.value
    }

    /// Lit un fichier choisi par l'utilisateur : taille verifiee AVANT la lecture (un fichier de
    /// plusieurs Go ne doit pas etre charge en memoire), lecture hors du thread principal.
    /// L'acces securise (`startAccessingSecurityScopedResource`) reste a la charge de l'appelant.
    static func readFile(at url: URL, maxBytes: Int = AttachmentPreparer.maxTextFileBytes) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if let size, size > maxBytes { throw AttachmentError.tooLarge }
            let data = try Data(contentsOf: url)
            guard data.count <= maxBytes else { throw AttachmentError.tooLarge }
            return data
        }.value
    }

    /// Fichier texte (UTF-8, sans octet nul) joint en ligne dans le message. Tout autre contenu est refusé.
    static func prepareFile(_ data: Data, filename: String, mimeType: String? = nil) throws -> PendingAttachment {
        guard data.count <= maxTextFileBytes else { throw AttachmentError.tooLarge }
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { throw AttachmentError.notText }
        return PendingAttachment(filename: filename, kind: .file, mimeType: mimeType ?? "text/plain", data: data)
    }

    static func dataURL(_ attachment: PendingAttachment) -> String {
        "data:\(attachment.mimeType);base64,\(attachment.data.base64EncodedString())"
    }

    private static func resized(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        let ratio = min(1, maxSide / longest)
        let size = CGSize(width: (image.size.width * image.scale * ratio).rounded(),
                          height: (image.size.height * image.scale * ratio).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private static func jpegName(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return (base.isEmpty ? "image" : base) + ".jpg"
    }

    /// Texte de la demande suivi de chaque fichier texte dans un bloc délimité par son nom
    /// (retours à la ligne retirés du nom : il ne peut pas fermer le bloc).
    static func text(_ text: String, files: [PendingAttachment]) -> String {
        guard !files.isEmpty else { return text }
        let blocks = files.map { file -> String in
            let name = file.filename.components(separatedBy: .newlines).joined(separator: " ")
            let content = String(decoding: file.data, as: UTF8.self)
            return "Fichier joint : « \(name) »\n----- début de \(name) -----\n\(content)\n----- fin de \(name) -----"
        }
        return text + "\n\n" + blocks.joined(separator: "\n\n")
    }
}

/// Valeur de `input` pour `POST /v1/runs` : texte seul, ou un message utilisateur a parties texte + `image_url`.
enum RunInput: Encodable, Equatable {
    case text(String)
    case withImages(text: String, dataURLs: [String])

    init(text: String, imageDataURLs: [String]) {
        self = imageDataURLs.isEmpty ? .text(text) : .withImages(text: text, dataURLs: imageDataURLs)
    }

    private struct Message: Encodable {
        let role = "user"
        let content: [Part]
    }
    private struct Part: Encodable {
        struct Image: Encodable { let url: String }
        let type: String
        var text: String?
        var image_url: Image?
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .text(text): try container.encode(text)
        case let .withImages(text, urls):
            let parts = [Part(type: "text", text: text)] + urls.map { Part(type: "image_url", image_url: .init(url: $0)) }
            try container.encode([Message(content: parts)])
        }
    }
}
