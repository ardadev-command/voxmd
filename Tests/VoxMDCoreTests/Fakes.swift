import Foundation
@testable import VoxMDCore

struct TestError: Error, Equatable, CustomStringConvertible {
    var message: String
    init(_ message: String = "boom") { self.message = message }
    var description: String { message }
}

/// Plays back a script; the last element repeats once the script is exhausted.
struct Script<Element: Sendable>: Sendable {
    private var steps: [Result<Element, TestError>]
    init(_ steps: [Result<Element, TestError>]) { self.steps = steps }

    mutating func next() throws -> Element {
        let step = steps.count > 1 ? steps.removeFirst() : steps[0]
        return try step.get()
    }
}

actor ScriptedTranscriber: Transcriber {
    private var script: Script<RawTranscription>
    private(set) var calls = 0
    private(set) var lastHints: TranscriptionHints?

    init(_ steps: [Result<RawTranscription, TestError>]) { script = Script(steps) }
    init(text: String, language: String? = "en") { self.init([.success(RawTranscription(text: text, language: language))]) }

    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        calls += 1
        lastHints = hints
        return try script.next()
    }
}

actor ScriptedOrganizer: Organizer {
    private var script: Script<[NoteItem]>
    private(set) var calls = 0

    init(_ steps: [Result<[NoteItem], TestError>]) { script = Script(steps) }
    init(items: [NoteItem]) { self.init([.success(items)]) }

    func organize(_ transcript: Transcript) async throws -> [NoteItem] {
        calls += 1
        return try script.next()
    }
}

actor RecordingStore: NoteStore {
    struct Call: Equatable { var items: [NoteItem]; var sourceID: String }

    private var failures: [TestError]
    private(set) var calls: [Call] = []

    init(failures: [TestError] = []) { self.failures = failures }

    func append(_ items: [NoteItem], source: Transcript) async throws {
        if !failures.isEmpty { throw failures.removeFirst() }
        calls.append(Call(items: items, sourceID: source.id))
    }
}

actor InMemoryJournal: Journal {
    private var entries: [String: JournalEntry] = [:]
    private var clips: [String: AudioClip] = [:]
    private(set) var claimed: Set<String> = []
    private var saveFailures: [TestError] = []
    private var staleSnapshot: [JournalEntry]?

    func begin(id: String, clip: AudioClip, createdAt: Date) async throws -> JournalEntry {
        let entry = JournalEntry(id: id, createdAt: createdAt, audioDuration: clip.duration)
        entries[id] = entry
        clips[id] = clip
        claimed.insert(id)
        return entry
    }

    func save(_ entry: JournalEntry) async throws {
        if !saveFailures.isEmpty { throw saveFailures.removeFirst() }
        entries[entry.id] = entry
    }

    func claim(id: String) async throws -> JournalClaim {
        guard let entry = entries[id], entry.stage != .done else { return .notPending }
        guard claimed.insert(id).inserted else { return .busy }
        return .claimed(entry)
    }

    func release(id: String) async { claimed.remove(id) }

    func failNextSave(with error: TestError) { saveFailures.append(error) }

    /// Makes the next `pending()` return `snapshot`, as if the entries changed right after they were listed.
    func returnOnNextPending(_ snapshot: [JournalEntry]) { staleSnapshot = snapshot }

    func audio(for entry: JournalEntry) async throws -> AudioClip {
        guard let clip = clips[entry.id] else { throw TestError("missing audio") }
        return clip
    }

    func pending() async throws -> [JournalEntry] {
        if let snapshot = staleSnapshot {
            staleSnapshot = nil
            return snapshot
        }
        return entries.values.filter { $0.stage != .done }.sorted { $0.createdAt < $1.createdAt }
    }

    func entry(_ id: String) -> JournalEntry? { entries[id] }
}

/// Hands out `ID1`, `ID2`, ... so tests can predict journal entry IDs.
final class IDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> String {
        lock.lock(); defer { lock.unlock() }
        count += 1
        return "ID\(count)"
    }
}

/// A clock tests can move by hand.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval

    init(_ start: TimeInterval = 1_700_000_000) { current = start }

    var seconds: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func advance(by interval: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        current += interval
    }

    var date: Date { Date(timeIntervalSince1970: seconds) }
}

extension NoteItem {
    static func sample(_ category: NoteCategory = .todo, _ title: String = "Sample") -> NoteItem {
        NoteItem(category: category, title: title, body: "\(title) body")
    }
}

extension AudioClip {
    static func silence(seconds: Double = 1) -> AudioClip {
        AudioClip(samples: [Float](repeating: 0, count: Int(seconds * Double(AudioClip.defaultSampleRate))))
    }
}

/// Gathers values from a `@Sendable` callback.
final class Collected<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []

    func add(_ value: Value) { lock.withLock { items.append(value) } }
    var values: [Value] { lock.withLock { items } }
}
