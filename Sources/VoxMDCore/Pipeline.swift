import Foundation
import Logging

public enum PipelineOutcome: Sendable, Equatable {
    case stored(count: Int)
    case nothingToStore
    /// A stage failed; the entry stays in the journal and can be retried.
    case deferred(entryID: String, message: String)
}

/// Turns a recording into Markdown notes: journal → transcribe → organise → store.
///
/// Every stage is persisted before the next one starts, so a failure (LLM unreachable, disk error,
/// crash) leaves the entry in the journal at the stage it reached and `retryPending()` resumes from there.
public actor Pipeline {
    private let transcriber: any Transcriber
    private let organizer: any Organizer
    private let store: any NoteStore
    private let journal: any Journal
    private let hints: TranscriptionHints
    private let logger: Logger
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String

    public init(
        transcriber: any Transcriber,
        organizer: any Organizer,
        store: any NoteStore,
        journal: any Journal,
        hints: TranscriptionHints = TranscriptionHints(),
        logger: Logger = Logger(label: "voxmd.pipeline"),
        now: @escaping @Sendable () -> Date = { Date() },
        makeID: @escaping @Sendable () -> String = { ULID.generate() }
    ) {
        self.transcriber = transcriber
        self.organizer = organizer
        self.store = store
        self.journal = journal
        self.hints = hints
        self.logger = logger
        self.now = now
        self.makeID = makeID
    }

    /// Journals the clip and runs it through every stage. Stage failures are reported as `.deferred`;
    /// only a failure to write the journal itself is thrown, because then nothing is safe.
    public func process(_ clip: AudioClip) async throws -> PipelineOutcome {
        let entry = try await journal.begin(id: makeID(), clip: clip, createdAt: now())
        return try await advance(entry)
    }

    /// Resumes every unfinished journal entry, oldest first.
    public func retryPending() async throws -> [PipelineOutcome] {
        var outcomes: [PipelineOutcome] = []
        for entry in try await journal.pending() {
            outcomes.append(try await advance(entry))
        }
        return outcomes
    }

    private func advance(_ start: JournalEntry) async throws -> PipelineOutcome {
        var entry = start

        if entry.stage == .recorded {
            let raw: RawTranscription
            do {
                let clip = try await journal.audio(for: entry)
                raw = try await transcriber.transcribe(clip, hints: hints)
            } catch {
                return try await deferStage(&entry, after: error)
            }
            let text = raw.text.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.transcript = Transcript(id: entry.id, text: text, language: raw.language, createdAt: entry.createdAt)
            entry.lastError = nil
            if text.isEmpty {
                entry.items = []
                entry.stage = .done
                try await journal.save(entry)
                logger.info("Empty transcript", metadata: ["entry": "\(entry.id)"])
                return .nothingToStore
            }
            entry.stage = .transcribed
            try await journal.save(entry)
        }

        if entry.stage == .transcribed {
            guard let transcript = entry.transcript else {
                return try await deferStage(&entry, after: PipelineError.missingTranscript)
            }
            do {
                entry.items = try await organizer.organize(transcript)
            } catch {
                return try await deferStage(&entry, after: error)
            }
            entry.stage = .organized
            entry.lastError = nil
            try await journal.save(entry)
        }

        if entry.stage == .organized {
            let items = entry.items ?? []
            if !items.isEmpty {
                guard let transcript = entry.transcript else {
                    return try await deferStage(&entry, after: PipelineError.missingTranscript)
                }
                do {
                    try await store.append(items, source: transcript)
                } catch {
                    return try await deferStage(&entry, after: error)
                }
            }
            entry.stage = .done
            entry.lastError = nil
            try await journal.save(entry)
            return items.isEmpty ? .nothingToStore : .stored(count: items.count)
        }

        return .nothingToStore
    }

    private func deferStage(_ entry: inout JournalEntry, after error: any Error) async throws -> PipelineOutcome {
        entry.attempts += 1
        entry.lastError = String(describing: error)
        try await journal.save(entry)
        logger.warning("Pipeline stage failed", metadata: [
            "entry": "\(entry.id)",
            "stage": "\(entry.stage.rawValue)",
            "error": "\(error)",
        ])
        return .deferred(entryID: entry.id, message: String(describing: error))
    }
}

public enum PipelineError: Error, Equatable {
    case missingTranscript
}
