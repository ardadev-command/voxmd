import Foundation
import VoxMDCore
#if Whisper
internal import CWhisper
#endif

/// Transcribes on this machine with whisper.cpp. Available when built with `--traits Whisper`.
///
/// The model is loaded on first use and kept in memory until `unload()` is called.
public final class WhisperTranscriber: Transcriber {
    public struct Settings: Sendable {
        public var modelPath: String
        /// Path to a ggml Silero VAD model. Voice activity detection is off when `nil`.
        public var vadModelPath: String?
        public var vad: VAD

        public init(modelPath: String, vadModelPath: String? = nil, vad: VAD = VAD()) {
            self.modelPath = modelPath
            self.vadModelPath = vadModelPath
            self.vad = vad
        }
    }

    /// How the voice activity detector cuts speech from silence. The defaults are whisper.cpp's own.
    public struct VAD: Sendable, Equatable {
        /// Speech probability above which audio counts as speech.
        public var threshold: Float
        public var minSpeechMs: Int
        public var minSilenceMs: Int
        public var speechPadMs: Int

        public init(threshold: Float = 0.5, minSpeechMs: Int = 250, minSilenceMs: Int = 100, speechPadMs: Int = 30) {
            self.threshold = threshold
            self.minSpeechMs = minSpeechMs
            self.minSilenceMs = minSilenceMs
            self.speechPadMs = speechPadMs
        }
    }

    public static var isAvailable: Bool {
        #if Whisper
        true
        #else
        false
        #endif
    }

    #if Whisper
    private let worker: WhisperWorker

    public init(settings: Settings) {
        worker = WhisperWorker(settings: settings)
    }

    public func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        try await worker.run { try $0.transcribe(clip, hints: hints) }
    }

    /// Frees the model. Call before the process exits: ggml's Metal backend asserts on live contexts at exit.
    public func unload() async {
        try? await worker.run { $0.unload() }
    }
    #else
    public init(settings: Settings) {}

    public func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        throw TranscriptionError.localBackendUnavailable
    }

    public func unload() async {}
    #endif
}

#if Whisper
/// Owns the whisper.cpp context and confines it to one serial queue.
///
/// `@unchecked Sendable`: the only mutable state is `context`, and it is touched exclusively from
/// closures running on `queue`. A dedicated queue also keeps the long, blocking inference call off
/// Swift's cooperative thread pool.
private final class WhisperWorker: @unchecked Sendable {
    private let settings: WhisperTranscriber.Settings
    private let queue = DispatchQueue(label: "voxmd.whisper")
    private var context: OpaquePointer?

    private static let silenceLogs: Void = {
        whisper_log_set({ _, _, _ in }, nil)
    }()

    init(settings: WhisperTranscriber.Settings) {
        self.settings = settings
    }

    deinit {
        if let context { whisper_free(context) }
    }

    func run<T: Sendable>(_ work: @escaping @Sendable (WhisperWorker) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try work(self) })
            }
        }
    }

    func unload() {
        if let context { whisper_free(context) }
        context = nil
    }

    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) throws -> RawTranscription {
        var language = hints.language ?? "auto"
        if language != "auto", whisper_lang_id(language) < 0 {
            throw TranscriptionError.unsupportedLanguage(language)
        }

        let context = try loadedContext()
        if whisper_is_multilingual(context) == 0 { language = "en" }

        let audio = clip.resampled(to: AudioClip.defaultSampleRate)
        guard !audio.isEmpty else { return RawTranscription(text: "") }

        let prompt = hints.initialPrompt ?? ""
        let vadModel = settings.vadModelPath ?? ""
        let code: Int32 = language.withCString { languagePointer in
            prompt.withCString { promptPointer in
                vadModel.withCString { vadPointer in
                    var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
                    params.print_progress = false
                    params.print_realtime = false
                    params.print_timestamps = false
                    params.print_special = false
                    params.no_context = true
                    params.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount)))
                    params.language = languagePointer
                    if !prompt.isEmpty { params.initial_prompt = promptPointer }
                    if !vadModel.isEmpty {
                        params.vad = true
                        params.vad_model_path = vadPointer
                        params.vad_params.threshold = settings.vad.threshold
                        params.vad_params.min_speech_duration_ms = Int32(settings.vad.minSpeechMs)
                        params.vad_params.min_silence_duration_ms = Int32(settings.vad.minSilenceMs)
                        params.vad_params.speech_pad_ms = Int32(settings.vad.speechPadMs)
                    }
                    return audio.samples.withUnsafeBufferPointer { samples in
                        whisper_full(context, params, samples.baseAddress, Int32(samples.count))
                    }
                }
            }
        }
        guard code == 0 else { throw TranscriptionError.inferenceFailed(code: code) }

        // Segments can split a UTF-8 character, so join the raw bytes before decoding.
        var bytes: [UInt8] = []
        for index in 0..<whisper_full_n_segments(context) {
            guard let segment = whisper_full_get_segment_text(context, index) else { continue }
            bytes.append(contentsOf: UnsafeBufferPointer(start: segment, count: strlen(segment)).map { UInt8(bitPattern: $0) })
        }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let detected = whisper_lang_str(whisper_full_lang_id(context)).map { String(cString: $0) }
        return RawTranscription(text: text, language: detected)
    }

    private func loadedContext() throws -> OpaquePointer {
        if let context { return context }
        _ = Self.silenceLogs
        let path = settings.modelPath
        guard FileManager.default.fileExists(atPath: path) else {
            throw TranscriptionError.modelNotFound(path: path)
        }
        if let vad = settings.vadModelPath, !FileManager.default.fileExists(atPath: vad) {
            throw TranscriptionError.modelNotFound(path: vad)
        }
        guard let loaded = whisper_init_from_file_with_params(path, whisper_context_default_params()) else {
            throw TranscriptionError.modelLoadFailed(path: path)
        }
        context = loaded
        return loaded
    }
}
#endif
