import Foundation
import Logging
import VoxMDCore

/// Journal stored as `<id>.json` + `<id>.wav` files in one directory.
///
/// A claim is a `flock` on `<id>.lock`. The lock file is deleted only once the entry is `done`: from then on
/// every claimant answers `notPending`, whether it locked the deleted file or a new one.
public actor FileJournal: Journal {
    private let directory: URL
    private let logger: Logger
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Locked descriptors of the entries claimed through this instance.
    private var claims: [String: Int32] = [:]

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
        // Lock before the JSON exists: the moment it does, `voxmd retry` can see the entry.
        let descriptor: Int32
        do {
            guard let locked = try FileLock.tryLock(at: lockURL(id)) else {
                throw StoreError.lockFailed(path: lockURL(id).path, errno: EWOULDBLOCK)
            }
            descriptor = locked
        } catch {
            // Without a lock we must not process the entry, but it can still be left for `retry`.
            try? write(entry)
            throw error
        }
        do {
            try write(entry)
        } catch {
            FileLock.unlock(descriptor)
            throw error
        }
        claims[id] = descriptor
        return entry
    }

    public func claim(id: String) async throws -> JournalClaim {
        guard claims[id] == nil else { return .busy }
        guard FileManager.default.fileExists(atPath: entryURL(id).path) else { return .notPending }
        guard let descriptor = try FileLock.tryLock(at: lockURL(id)) else { return .busy }

        let entry: JournalEntry
        do {
            entry = try read(entryURL(id))
        } catch {
            FileLock.unlock(descriptor)
            throw error
        }
        guard entry.stage != .done else {
            removeLockFile(id)
            FileLock.unlock(descriptor)
            return .notPending
        }
        claims[id] = descriptor
        return .claimed(entry)
    }

    public func release(id: String) async {
        guard let descriptor = claims.removeValue(forKey: id) else { return }
        if (try? read(entryURL(id)))?.stage == .done { removeLockFile(id) }
        FileLock.unlock(descriptor)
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
    private func lockURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).lock") }

    private func removeLockFile(_ id: String) {
        try? FileManager.default.removeItem(at: lockURL(id))
    }

    private func read(_ url: URL) throws -> JournalEntry {
        try decoder.decode(JournalEntry.self, from: Data(contentsOf: url))
    }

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
                entries.append(try read(file))
            } catch {
                logger.warning("Skipping unreadable journal entry", metadata: [
                    "file": "\(file.lastPathComponent)", "error": "\(error)",
                ])
            }
        }
        return entries.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }
}
