import Foundation
import Logging

public enum PipelineOutcome: Sendable, Equatable {
    case stored(count: Int)
    case nothingToStore
    /// A stage failed; the entry stays in the journal and can be retried.
    case deferred(entryID: String, message: String)
}

/// What `Pipeline.retryPending()` did.
public struct RetryReport: Sendable, Equatable {
    /// One outcome per entry this call processed, oldest first.
    public var outcomes: [PipelineOutcome]
    /// Entries left alone because another worker was processing them.
    public var busy: [String]

    public init(outcomes: [PipelineOutcome] = [], busy: [String] = []) {
        self.outcomes = outcomes
        self.busy = busy
    }
}

/// Turns a recording into Markdown notes: journal → transcribe → organise → store.
///
/// Every stage is persisted before the next one starts, so a failure (LLM unreachable, disk error,
/// crash) leaves the entry in the journal at the stage it reached and `retryPending()` resumes from there.
/// An entry is claimed in the journal for as long as it is being worked on, so pipelines sharing a journal,
/// even from different processes, never process the same entry at the same time.
public actor Pipeline {
    private let transcriber: any Transcriber
    private let organizer: any Organizer
    private let store: any NoteStore
    private let journal: any Journal
    private let hints: TranscriptionHints
    private let silenceThresholdDB: Double?
    private let logger: Logger
    private let now: @Sendable () -> Date
    private let makeID: @Sendable () -> String

    public init(
        transcriber: any Transcriber,
        organizer: any Organizer,
        store: any NoteStore,
        journal: any Journal,
        hints: TranscriptionHints = TranscriptionHints(),
        silenceThresholdDB: Double? = nil,
        logger: Logger = Logger(label: "voxmd.pipeline"),
        now: @escaping @Sendable () -> Date = { Date() },
        makeID: @escaping @Sendable () -> String = { ULID.generate() }
    ) {
        self.transcriber = transcriber
        self.organizer = organizer
        self.store = store
        self.journal = journal
        self.hints = hints
        self.silenceThresholdDB = silenceThresholdDB
        self.logger = logger
        self.now = now
        self.makeID = makeID
    }

    /// Journals the clip and runs it through every stage. Stage failures are reported as `.deferred`;
    /// only a failure to write the journal itself is thrown, because then nothing is safe.
    public func process(_ clip: AudioClip) async throws -> PipelineOutcome {
        let entry = try await journal.begin(id: makeID(), clip: clip, createdAt: now())
        return try await advanceClaimed(entry)
    }

    /// The unfinished journal entries, oldest first, whether or not someone is working on them.
    public func pendingEntries() async throws -> [JournalEntry] {
        try await journal.pending()
    }

    /// Resumes unfinished journal entries that nobody else is working on, oldest first.
    ///
    /// - Parameters:
    ///   - ids: Only resume these entries; `nil` resumes all of them.
    ///   - onEntry: Called with each entry's ID and outcome as soon as it is processed, so a caller can show
    ///     progress while a slow stage runs for the next one.
    public func retryPending(
        only ids: Set<String>? = nil,
        onEntry: (@Sendable (String, PipelineOutcome) -> Void)? = nil
    ) async throws -> RetryReport {
        var report = RetryReport()
        for candidate in try await journal.pending() where ids?.contains(candidate.id) ?? true {
            // `candidate` may be stale by now; only the entry returned with the claim is safe to resume.
            switch try await journal.claim(id: candidate.id) {
            case .claimed(let entry):
                let outcome = try await advanceClaimed(entry)
                report.outcomes.append(outcome)
                onEntry?(entry.id, outcome)
            case .busy:
                report.busy.append(candidate.id)
            case .notPending:
                continue
            }
        }
        return report
    }

    /// Runs `advance` on an entry this pipeline has claimed and releases the claim afterwards.
    private func advanceClaimed(_ entry: JournalEntry) async throws -> PipelineOutcome {
        do {
            let outcome = try await advance(entry)
            await journal.release(id: entry.id)
            return outcome
        } catch {
            await journal.release(id: entry.id)
            throw error
        }
    }

    private func advance(_ start: JournalEntry) async throws -> PipelineOutcome {
        var entry = start

        if entry.stage == .recorded {
            let raw: RawTranscription
            do {
                let clip = try await journal.audio(for: entry)
                if let threshold = silenceThresholdDB, clip.peakDB < threshold {
                    // The audio is already in the journal; speech models only invent text over silence.
                    logger.info("Recording is silent", metadata: ["entry": "\(entry.id)", "peak_db": "\(clip.peakDB)"])
                    raw = RawTranscription(text: "")
                } else {
                    raw = try await transcriber.transcribe(clip, hints: hints)
                }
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
