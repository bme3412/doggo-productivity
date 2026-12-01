import CryptoKit
import Foundation

/// A locally prepared phone reading edition tied to one saved item's source text.
struct LibraryReadingEdition: Codable {
    static let version = 1

    enum Block: Codable {
        case paragraph(text: String)
        case heading(text: String, chapter: String?)
        case code(label: String, text: String)
        case table(caption: String, headers: [String], rows: [[String]])
        case figure(caption: String, flows: [Flow])
    }

    struct Flow: Codable {
        struct Step: Codable {
            let title: String
            let detail: String?
        }

        let label: String?
        let steps: [Step]
        let loopNote: String?
    }

    let blocks: [Block]

    static func url(for id: Int64, rawText: String, in directory: URL) -> URL {
        let digest = SHA256.hash(data: Data(rawText.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("reading-editions", isDirectory: true)
            .appendingPathComponent("\(id)-\(digest).json")
    }

    /// Returns nil for a missing, unreadable, or empty edition so the item falls back to its plain transcript.
    static func load(for id: Int64, rawText: String, in directory: URL) -> Self? {
        let file = url(for: id, rawText: rawText, in: directory)
        guard let data = try? Data(contentsOf: file),
              let edition = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        return edition.blocks.isEmpty ? nil : edition
    }
}
