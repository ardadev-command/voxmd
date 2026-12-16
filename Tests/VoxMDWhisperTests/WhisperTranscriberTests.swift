import Foundation
import Testing
import VoxMDCore
@testable import VoxMDWhisper

#if Whisper
/// Smoke tests for the C integration. They use the weightless model and the sample recording that
/// ship in the whisper.cpp submodule, so nothing is downloaded and the transcribed text is not asserted.
@Suite(.serialized) struct WhisperTranscriberTests {
    private let vendor = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Vendor/whisper.cpp")

    private var model: String { vendor.appendingPathComponent("models/for-tests-ggml-tiny.bin").path }

    private func sample() throws -> AudioClip {
        let clip = try WAV.decode(Data(contentsOf: vendor.appendingPathComponent("samples/jfk.wav")))
        return AudioClip(samples: Array(clip.samples.prefix(clip.sampleRate * 2)), sampleRate: clip.sampleRate)
    }

    @Test func loadsAModelAndRunsInference() async throws {
        let transcriber = WhisperTranscriber(settings: .init(modelPath: model))
        _ = try await transcriber.transcribe(sample(), hints: .init(language: "en"))
        await transcriber.unload()
    }

    @Test func reportsAMissingModel() async {
        let transcriber = WhisperTranscriber(settings: .init(modelPath: "/nonexistent/model.bin"))
        await #expect(throws: TranscriptionError.modelNotFound(path: "/nonexistent/model.bin")) {
            try await transcriber.transcribe(sample(), hints: .init())
        }
    }

    @Test func reportsAFileThatIsNotAModel() async {
        let path = vendor.appendingPathComponent("samples/jfk.wav").path
        let transcriber = WhisperTranscriber(settings: .init(modelPath: path))
        await #expect(throws: TranscriptionError.modelLoadFailed(path: path)) {
            try await transcriber.transcribe(sample(), hints: .init())
        }
    }

    @Test func rejectsAnUnknownLanguage() async {
        let transcriber = WhisperTranscriber(settings: .init(modelPath: model))
        await #expect(throws: TranscriptionError.unsupportedLanguage("klingon")) {
            try await transcriber.transcribe(sample(), hints: .init(language: "klingon"))
        }
    }
}
#else
@Suite struct WhisperTranscriberTests {
    @Test func explainsHowToEnableTheLocalBackend() async {
        let transcriber = WhisperTranscriber(settings: .init(modelPath: "unused"))
        await #expect(throws: TranscriptionError.localBackendUnavailable) {
            try await transcriber.transcribe(AudioClip(samples: [0]), hints: .init())
        }
    }
}
#endif
