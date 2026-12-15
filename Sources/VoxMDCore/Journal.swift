import Foundation

/// How far a recording has progressed through the pipeline.
public enum JournalStage: String, Sendable, Codable, Comparable {
    case recorded       // audio persisted, not transcribed yet
    case transcribed    // transcript persisted, not organised yet
    case organized      // items persisted, not written to the output files yet
    case done

    private var rank: Int {
        switch self {
        case .recorded: 0
        case .transcribed: 1
        case .organized: 2
        case .done: 3
        }
    }

    public static func < (lhs: JournalStage, rhs: JournalStage) -> Bool { lhs.rank < rhs.rank }
}

public struct JournalEntry: Sendable, Codable, Equatable {
    public var id: String
    public var createdAt: Date
    public var audioDuration: TimeInterval
    public var stage: JournalStage
    public var transcript: Transcript?
    public var items: [NoteItem]?
    public var attempts: Int
    public var lastError: String?

    public init(
        id: String,
        createdAt: Date,
        audioDuration: TimeInterval,
        stage: JournalStage = .recorded,
        transcript: Transcript? = nil,
        items: [NoteItem]? = nil,
        attempts: Int = 0,
        lastError: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.audioDuration = audioDuration
        self.stage = stage
        self.transcript = transcript
        self.items = items
        self.attempts = attempts
        self.lastError = lastError
    }
}

/// Durable record of every recording, so a failure in a later stage never loses what was said.
public protocol Journal: Sendable {
    /// Persists the audio and creates an entry in the `recorded` stage.
    func begin(id: String, clip: AudioClip, createdAt: Date) async throws -> JournalEntry
    func save(_ entry: JournalEntry) async throws
    func audio(for entry: JournalEntry) async throws -> AudioClip
    /// Entries that are not `done`, oldest first.
    func pending() async throws -> [JournalEntry]
}
