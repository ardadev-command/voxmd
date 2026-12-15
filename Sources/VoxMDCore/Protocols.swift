import Foundation

public enum HotkeyEvent: Sendable, Equatable {
    case pressed
    case released
}

public protocol HotkeyMonitor: Sendable {
    /// Emits key-down and key-up events of the configured hotkey.
    func events() -> AsyncStream<HotkeyEvent>
}

public protocol AudioRecorder: Sendable {
    func start() async throws
    /// Stops recording and returns the captured 16 kHz mono audio.
    func stop() async throws -> AudioClip
}

public protocol Transcriber: Sendable {
    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription
}

public protocol Organizer: Sendable {
    /// Splits a transcript into categorised items. An empty array means nothing worth keeping.
    func organize(_ transcript: Transcript) async throws -> [NoteItem]
}

public protocol NoteStore: Sendable {
    /// Appends items to the output files. Must be idempotent per `(source.id, index)`.
    func append(_ items: [NoteItem], source: Transcript) async throws
}

public enum NotifierEvent: Sendable, Equatable {
    case recordingStarted
    case recordingDiscarded(reason: DiscardReason)
    case recordingStopped(queued: Int)
    case stored(count: Int)
    case nothingToStore
    case deferred(message: String)
    case failure(message: String)

    public enum DiscardReason: Sendable, Equatable {
        case tooShort
        case empty
    }
}

public protocol Notifier: Sendable {
    func notify(_ event: NotifierEvent) async
}
