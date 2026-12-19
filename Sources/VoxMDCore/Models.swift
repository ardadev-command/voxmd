import Foundation

/// Mono PCM audio, normalised to `-1...1`. Whisper expects 16 kHz.
public struct AudioClip: Sendable, Equatable {
    public static let defaultSampleRate = 16_000

    public var samples: [Float]
    public var sampleRate: Int

    public init(samples: [Float], sampleRate: Int = AudioClip.defaultSampleRate) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0
    }

    public var isEmpty: Bool { samples.isEmpty }

    /// The largest absolute sample value; 0 for digital silence.
    public var peak: Float { samples.reduce(0) { max($0, abs($1)) } }

    /// `peak` in decibels relative to full scale (0 dB); `-.infinity` for digital silence.
    public var peakDB: Double { peak > 0 ? 20 * log10(Double(peak)) : -.infinity }
}

/// Optional hints that steer speech recognition.
public struct TranscriptionHints: Sendable, Equatable {
    /// ISO language code (`"en"`, `"tr"`), or `nil` for automatic detection.
    public var language: String?
    /// Vocabulary hint: project names, jargon and similar terms.
    public var initialPrompt: String?

    public init(language: String? = nil, initialPrompt: String? = nil) {
        self.language = language
        self.initialPrompt = initialPrompt
    }
}

/// What a `Transcriber` returns; the pipeline turns it into a `Transcript`.
public struct RawTranscription: Sendable, Equatable {
    public var text: String
    public var language: String?

    public init(text: String, language: String? = nil) {
        self.text = text
        self.language = language
    }
}

/// A transcribed recording, identified by the ID of its journal entry.
public struct Transcript: Sendable, Codable, Equatable {
    public var id: String
    public var text: String
    public var language: String?
    public var createdAt: Date

    public init(id: String, text: String, language: String? = nil, createdAt: Date) {
        self.id = id
        self.text = text
        self.language = language
        self.createdAt = createdAt
    }
}

public enum NoteCategory: String, Sendable, Codable, CaseIterable {
    case todo
    case idea
    case techNote = "tech_note"
}

/// One organised piece of a transcript.
public struct NoteItem: Sendable, Codable, Equatable {
    public var category: NoteCategory
    /// Short heading.
    public var title: String
    /// Cleaned-up content.
    public var body: String
    public var tags: [String]
    /// Set when an idea or note belongs to a named project.
    public var project: String?
    /// Raw due-date phrase if one was spoken ("tomorrow", "by Friday").
    public var due: String?

    public init(
        category: NoteCategory,
        title: String,
        body: String,
        tags: [String] = [],
        project: String? = nil,
        due: String? = nil
    ) {
        self.category = category
        self.title = title
        self.body = body
        self.tags = tags
        self.project = project
        self.due = due
    }
}
