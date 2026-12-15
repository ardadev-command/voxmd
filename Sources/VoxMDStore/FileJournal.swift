import Foundation
import Logging
import VoxMDCore

/// Journal stored as `<id>.json` + `<id>.wav` files in one directory.
public actor FileJournal: Journal {
    private let directory: URL
    private let logger: Logger
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directory: URL, logger: Logger = Logger(label: "voxmd.journal")) {
        self.directory = directory
        self.logger = logger

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func begin(id: String, clip: AudioClip, createdAt: Date) async throws -> JournalEntry {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Audio first: if we crash between the two writes, the recording is still on disk.
        try WAV.encode(clip).write(to: audioURL(id), options: .atomic)
        let entry = JournalEntry(id: id, createdAt: createdAt, audioDuration: clip.duration)
        try write(entry)
        return entry
    }

    public func save(_ entry: JournalEntry) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(entry)
    }

    public func audio(for entry: JournalEntry) async throws -> AudioClip {
        try WAV.decode(Data(contentsOf: audioURL(entry.id)))
    }

    public func pending() async throws -> [JournalEntry] {
        try allEntries().filter { $0.stage != .done }
    }

    /// Deletes the WAV of finished entries created before `cutoff`. Returns how many were removed.
    @discardableResult
    public func pruneAudio(createdBefore cutoff: Date) async throws -> Int {
        var removed = 0
        for entry in try allEntries() where entry.stage == .done && entry.createdAt < cutoff {
            let url = audioURL(entry.id)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Files

    private func entryURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).json") }
    private func audioURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).wav") }

    private func write(_ entry: JournalEntry) throws {
        try encoder.encode(entry).write(to: entryURL(entry.id), options: .atomic)
    }

    /// Every readable entry, oldest first. Corrupt files are skipped with a warning, not fatal.
    private func allEntries() throws -> [JournalEntry] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var entries: [JournalEntry] = []
        for file in files where file.pathExtension == "json" {
            do {
                entries.append(try decoder.decode(JournalEntry.self, from: Data(contentsOf: file)))
            } catch {
                logger.warning("Skipping unreadable journal entry", metadata: [
                    "file": "\(file.lastPathComponent)", "error": "\(error)",
                ])
            }
        }
        return entries.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }
}
