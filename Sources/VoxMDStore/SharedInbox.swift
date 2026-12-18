import Foundation
import VoxMDCore

/// The inbox inside the notes folder, which a sync service may share between several machines.
///
/// A `flock` does not cross machines and sync services offer nothing atomic to build a lock on, so every
/// machine journals into its own subdirectory and only processes what is in there. Entries of other
/// machines, and entries directly in the inbox (written before it was split up, so their owner is unknown),
/// are left alone until the user adopts them.
public struct SharedInbox: Sendable {
    public enum AdoptResult: Sendable, Equatable {
        case adopted
        /// Another process on this machine is working on the entry.
        case busy
        /// No unfinished entry with that ID exists outside this machine's own directory.
        case notFound
    }

    private let directory: URL
    /// Where this machine's `FileJournal` lives.
    public let ownDirectory: URL

    public init(directory: URL, machine: String) {
        self.directory = directory
        self.ownDirectory = directory.appendingPathComponent(machine, isDirectory: true)
    }

    /// Unfinished entries this machine will not process on its own, oldest first.
    public func foreignPending() async throws -> [JournalEntry] {
        var entries: [JournalEntry] = []
        for source in try foreignDirectories() {
            entries += try await FileJournal(directory: source).pending()
        }
        return entries.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Moves an unfinished entry and its audio into this machine's directory, so its journal picks it up.
    ///
    /// Only safe if the machine that made the recording is no longer going to process it; that is for the
    /// user to decide.
    public func adopt(id: String) async throws -> AdoptResult {
        for source in try foreignDirectories() {
            // Matching against the listing also keeps an ID like `../x` from ever becoming a path.
            guard try await FileJournal(directory: source).pending().contains(where: { $0.id == id }) else {
                continue
            }

            let lock = source.appendingPathComponent("\(id).lock")
            guard let descriptor = try FileLock.tryLock(at: lock) else { return .busy }
            defer { FileLock.unlock(descriptor) }

            let files = FileManager.default
            try files.createDirectory(at: ownDirectory, withIntermediateDirectories: true)
            // Audio first: the entry becomes visible with its JSON, and by then the audio must be in place.
            // An interrupted adoption leaves the JSON behind, so running it again finishes the move.
            for name in ["\(id).wav", "\(id).json"] {
                let from = source.appendingPathComponent(name)
                let to = ownDirectory.appendingPathComponent(name)
                guard files.fileExists(atPath: from.path) else { continue }
                if files.fileExists(atPath: to.path) { try files.removeItem(at: to) }
                try files.moveItem(at: from, to: to)
            }
            try? files.removeItem(at: lock)
            return .adopted
        }
        return .notFound
    }

    /// Directories of other machines that have used this folder, a sign that it is synced.
    public func otherMachines() -> [String] {
        (try? otherMachineDirectories().map(\.lastPathComponent)) ?? []
    }

    /// The inbox itself and the subdirectories of all other machines.
    private func foreignDirectories() throws -> [URL] {
        [directory] + (FileManager.default.fileExists(atPath: directory.path) ? try otherMachineDirectories() : [])
    }

    private func otherMachineDirectories() throws -> [URL] {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return [] }
        return try files.contentsOfDirectory(atPath: directory.path)
            .sorted()
            .filter { $0 != ownDirectory.lastPathComponent }
            .map { directory.appendingPathComponent($0, isDirectory: true) }
            .filter { url in
                var isDirectory: ObjCBool = false
                return files.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
    }
}
