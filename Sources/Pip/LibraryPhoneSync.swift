import Combine
import CryptoKit
import Foundation
import SQLite3

@MainActor
final class LibraryPhoneSync: ObservableObject {
    enum Status: Equatable {
        case off, updating, updated(Int), failed(String)
    }

    private struct Settings: Codable {
        var folder: URL?
        var libraryID = UUID()
    }

    static let folderName = "Doggo Library"

    static var iCloudDrive: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    @Published private(set) var status = Status.off
    @Published private var settings = Settings()

    var folder: URL? { settings.folder }

    private let databaseURL: URL
    private let settingsURL: URL
    private var revision = UUID()
    private var needsUpdate = false
    private var worker: Task<Void, Never>?
    private var activeWrite: Task<Int, Error>?

    init(databaseURL: URL) {
        self.databaseURL = databaseURL
        settingsURL = databaseURL.deletingLastPathComponent().appendingPathComponent("phone-library-sync.json")
        if FileManager.default.fileExists(atPath: settingsURL.path) {
            do {
                settings = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: settingsURL))
            } catch {
                status = .failed("Doggo couldn’t read the saved iPhone Sync settings.")
            }
        }
    }

    @discardableResult
    func enable(in parent: URL) -> Bool {
        let target = parent.lastPathComponent == Self.folderName
            ? parent : parent.appendingPathComponent(Self.folderName, isDirectory: true)
        return setFolder(target)
    }

    func disable() {
        _ = setFolder(nil)
    }

    private func setFolder(_ folder: URL?) -> Bool {
        var updated = settings
        updated.folder = folder
        do {
            try JSONEncoder().encode(updated).write(to: settingsURL, options: .atomic)
            settings = updated
            revision = UUID()
            activeWrite?.cancel()
            if folder == nil {
                needsUpdate = false
                status = .off
            } else {
                refresh()
            }
            return true
        } catch {
            status = .failed("Doggo couldn’t save your iPhone Sync settings.")
            return false
        }
    }

    /// Called after the Library commits a change. A save during an export schedules another snapshot.
    func refresh() {
        guard folder != nil else { return }
        needsUpdate = true
        guard worker == nil else { return }
        status = .updating
        worker = Task { [weak self] in await self?.publishChanges() }
    }

    private func publishChanges() async {
        defer { worker = nil }
        while needsUpdate, let folder {
            needsUpdate = false
            status = .updating
            let currentRevision = revision
            let libraryID = settings.libraryID
            let databaseURL = databaseURL
            let write = Task.detached(priority: .utility) {
                try LibraryPhoneMirror.publish(databaseURL: databaseURL, folder: folder, libraryID: libraryID)
            }
            activeWrite = write
            let result = await write.result
            activeWrite = nil
            guard currentRevision == revision else { continue }
            switch result {
            case .success(let count): status = .updated(count)
            case .failure(let error): status = .failed(error.localizedDescription)
            }
        }
    }
}

private enum LibraryPhoneMirror {
    private enum ExportError: LocalizedError {
        case libraryUnreadable, folderUnavailable, folderInUse, fileConflict

        var errorDescription: String? {
            switch self {
            case .libraryUnreadable: return "Doggo couldn’t read the saved Library. Try updating again."
            case .folderUnavailable: return "The iCloud Drive folder is unavailable. Choose it again in Finder."
            case .folderInUse: return "This folder already belongs to another Doggo Library. Choose a different folder."
            case .fileConflict: return "A file in the sync folder has the same name as a Library PDF. Move it and try again."
            }
        }
    }

    private struct Entry: Encodable {
        var record: TranscriptRecord
        let rawText: String
        let highlights: [String]
        let readingEdition: LibraryReadingEdition?
    }

    private struct Manifest: Codable {
        struct File: Codable {
            let name: String
            var fingerprint: String?
        }

        let libraryID: UUID
        var files: [String: File] = [:]
    }

    static func publish(databaseURL: URL, folder: URL, libraryID: UUID) throws -> Int {
        let entries = try readLibrary(databaseURL)
        try Task.checkCancellation()
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.deletingLastPathComponent().path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw ExportError.folderUnavailable }

        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<Int, Error>?
        coordinator.coordinate(writingItemAt: folder, options: .forMerging, error: &coordinationError) { target in
            result = Result { try write(entries, to: target, libraryID: libraryID) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ExportError.folderUnavailable }
        return try result.get()
    }

    private static func write(_ entries: [Entry], to folder: URL, libraryID: UUID) throws -> Int {
        try Task.checkCancellation()
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let folderValues = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folderValues.isDirectory == true, folderValues.isSymbolicLink != true else {
            throw ExportError.folderUnavailable
        }
        let manifestURL = folder.appendingPathComponent(".doggo-library.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var manifest = Manifest(libraryID: libraryID)
        if try hasRegularFile(at: manifestURL) {
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            guard manifest.libraryID == libraryID else { throw ExportError.folderInUse }
        } else {
            try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        }

        for (id, asset) in manifest.files {
            guard Int64(id).map({ String($0) == id && $0 > 0 }) == true,
                  asset.name.hasSuffix(" (\(id)).pdf"), asset.name.rangeOfCharacter(from: invalidFilename) == nil else {
                throw ExportError.fileConflict
            }
        }

        for entry in entries {
            try Task.checkCancellation()
            let id = String(entry.record.id)
            let editionVersion = entry.readingEdition == nil ? "" : ".\(LibraryReadingEdition.version)"
            let digest = SHA256.hash(data: try encoder.encode(entry))
            let fingerprint = "\(LibraryReadingPDF.version)\(editionVersion):" + Data(digest).base64EncodedString()
            let asset = manifest.files[id] ?? Manifest.File(name: filename(for: entry.record), fingerprint: nil)
            let destination = folder.appendingPathComponent(asset.name)
            let exists = try hasRegularFile(at: destination)
            if asset.fingerprint == fingerprint, exists { continue }
            if manifest.files[id] == nil {
                guard !exists else { throw ExportError.fileConflict }
                // Register the name before writing so an interrupted export can resume safely.
                manifest.files[id] = asset
                try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
            }
            let pdf = try LibraryReadingPDF.render(entry.record, rawText: entry.rawText,
                                                   highlights: entry.highlights, edition: entry.readingEdition)
            try Task.checkCancellation()
            try pdf.write(to: destination, options: .atomic)
            manifest.files[id]?.fingerprint = fingerprint
            try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        }

        let liveIDs = Set(entries.map { String($0.record.id) })
        for id in Set(manifest.files.keys).subtracting(liveIDs) {
            try Task.checkCancellation()
            guard let asset = manifest.files[id] else { continue }
            let destination = folder.appendingPathComponent(asset.name)
            if try hasRegularFile(at: destination) { try fm.removeItem(at: destination) }
            manifest.files.removeValue(forKey: id)
            try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        }
        return entries.count
    }

    private static let invalidFilename = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)

    private static func filename(for record: TranscriptRecord) -> String {
        let title = String(record.title.unicodeScalars.prefix(48))
            .components(separatedBy: invalidFilename).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "\(title.isEmpty ? "Untitled transcript" : title) (\(record.id)).pdf"
    }

    private static func hasRegularFile(at url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ExportError.fileConflict }
        return true
    }

    /// Read a consistent snapshot on the background worker using a read-only SQLite connection.
    private static func readLibrary(_ url: URL) throws -> [Entry] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw ExportError.libraryUnreadable
        }
        sqlite3_busy_timeout(db, 2000)
        guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { throw ExportError.libraryUnreadable }

        var highlights: [Int64: [String]] = [:]
        try read(db, "SELECT transcript_id, text FROM transcript_highlights ORDER BY part, location, id") { row in
            highlights[sqlite3_column_int64(row, 0), default: []].append(try text(row, 1))
        }

        let decoder = JSONDecoder()
        let directory = url.deletingLastPathComponent()
        var entries: [Entry] = []
        try read(db, "SELECT id, created_at, data, raw FROM transcripts ORDER BY id") { row in
            let id = sqlite3_column_int64(row, 0)
            let metadata = try text(row, 2)
            guard id > 0, var record = try? decoder.decode(TranscriptRecord.self, from: Data(metadata.utf8)) else {
                throw ExportError.libraryUnreadable
            }
            record.id = id
            record.createdAt = Date(timeIntervalSince1970: sqlite3_column_double(row, 1))
            let rawText = try text(row, 3)
            let readingEdition = LibraryReadingEdition.load(for: id, rawText: rawText, in: directory)
            entries.append(Entry(record: record, rawText: rawText, highlights: highlights[id] ?? [],
                                 readingEdition: readingEdition))
        }
        return entries
    }

    private static func read(_ db: OpaquePointer?, _ sql: String, row: (OpaquePointer) throws -> Void) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw ExportError.libraryUnreadable
        }
        defer { sqlite3_finalize(statement) }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try Task.checkCancellation()
            try row(statement)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw ExportError.libraryUnreadable }
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) throws -> String {
        guard let bytes = sqlite3_column_text(row, column) else { throw ExportError.libraryUnreadable }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, column))), as: UTF8.self)
    }
}
