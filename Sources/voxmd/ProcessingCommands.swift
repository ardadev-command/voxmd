import ArgumentParser
import Foundation
import VoxMDConfig
import VoxMDCore
import VoxMDWhisper

extension ConfigOptions {
    /// Loads the configuration. A missing file at the default location means "use the defaults";
    /// a missing file that was named explicitly is an error.
    func load() throws -> VoxMDConfig {
        if config == nil, !FileManager.default.fileExists(atPath: url.path) { return .default }
        do {
            return try ConfigLoader.load(from: url)
        } catch let error as ConfigError {
            throw ValidationError(error.description)
        }
    }
}

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Transcribe a WAV file and file its contents into your Markdown notes."
    )

    @OptionGroup var options: ConfigOptions

    @Argument(help: "A WAV file (16-bit PCM or 32-bit float, any sample rate).")
    var file: String

    func run() async throws {
        let config = try options.load()
        if config.whisper.backend == .local, !WhisperTranscriber.isAvailable {
            throw ValidationError(TranscriptionError.localBackendUnavailable.description)
        }

        let url = ConfigPaths.expand(file)
        let clip: AudioClip
        do {
            clip = try WAV.decode(Data(contentsOf: url)).resampled(to: AudioClip.defaultSampleRate)
        } catch let error as WAVError {
            throw ValidationError("\(url.path): \(error). Other formats can be converted with: ffmpeg -i input -c:a pcm_s16le output.wav")
        } catch {
            throw ValidationError("Could not read \(url.path): \(error.localizedDescription)")
        }
        guard !clip.isEmpty else { throw ValidationError("\(url.path) contains no audio.") }

        let runtime = Runtime(config: config)
        let outcome: PipelineOutcome
        do {
            outcome = try await runtime.pipeline.process(clip)
        } catch {
            await runtime.shutdown()
            printError("Could not save the recording to the journal: \(error)")
            throw ExitCode.failure
        }
        await runtime.shutdown()

        switch outcome {
        case .stored(let count):
            print("Saved \(count) \(count == 1 ? "note" : "notes") to \(runtime.outputDirectory.path)")
        case .nothingToStore:
            print("Nothing to save: no notes were found in the recording.")
        case .deferred(let id, let message):
            printError("Could not finish: \(message)")
            printError("The recording is safe (entry \(id)). Fix the problem and run: voxmd retry")
            throw ExitCode.failure
        }
    }
}

struct Retry: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Finish recordings that could not be processed earlier."
    )

    @OptionGroup var options: ConfigOptions

    func run() async throws {
        let runtime = Runtime(config: try options.load())
        let report: RetryReport
        do {
            report = try await runtime.pipeline.retryPending()
        } catch {
            await runtime.shutdown()
            printError("Could not read or update the journal: \(error)")
            throw ExitCode.failure
        }
        await runtime.shutdown()

        for id in report.busy {
            print("\(id): being processed by another voxmd process, skipped.")
        }
        let outcomes = report.outcomes
        guard !outcomes.isEmpty else {
            if report.busy.isEmpty { print("Nothing to retry.") }
            return
        }

        var saved = 0
        var empty = 0
        var failed = 0
        for outcome in outcomes {
            switch outcome {
            case .stored(let count):
                saved += count
            case .nothingToStore:
                empty += 1
            case .deferred(let id, let message):
                failed += 1
                printError("\(id): \(message)")
            }
        }
        print("Recordings: \(outcomes.count). Notes saved: \(saved). Without notes: \(empty). Still pending: \(failed).")
        if failed > 0 { throw ExitCode.failure }
    }
}
