import ArgumentParser
import Foundation
import VoxMDConfig
import VoxMDCore
import VoxMDStore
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
        if let hint = runtime.syncHint { printError(hint) }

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
        abstract: "Finish recordings that could not be processed earlier.",
        discussion: """
            Only recordings made on this machine are processed. If the notes folder is synced, unfinished \
            recordings from other machines are listed, and can be taken over with --adopt.
            """
    )

    @OptionGroup var options: ConfigOptions

    @Option(
        name: .long,
        help: ArgumentHelp(
            "Take over an unfinished recording from another machine. Can be repeated.",
            discussion: "Only do this if that machine will not finish it itself, or the notes may be saved twice.",
            valueName: "id"
        )
    )
    var adopt: [String] = []

    func run() async throws {
        let runtime = Runtime(config: try options.load())
        var adoptionFailed = false
        let report: RetryReport
        let foreign: [JournalEntry]
        do {
            for id in adopt {
                switch try await runtime.inbox.adopt(id: id) {
                case .adopted:
                    continue
                case .busy:
                    printError("\(id): being processed by another voxmd process, not adopted.")
                case .notFound:
                    printError("\(id): no unfinished recording from another machine has this ID.")
                }
                adoptionFailed = true
            }
            report = try await runtime.pipeline.retryPending()
            foreign = try await runtime.inbox.foreignPending()
        } catch {
            await runtime.shutdown()
            printError("Could not read or update the journal: \(error)")
            throw ExitCode.failure
        }
        await runtime.shutdown()

        for id in report.busy {
            print("\(id): being processed by another voxmd process, skipped.")
        }
        let failed = summarize(report)
        if !foreign.isEmpty { describe(foreign) }
        if let hint = runtime.syncHint { printError(hint) }
        if failed || adoptionFailed { throw ExitCode.failure }
    }

    /// Prints what happened to this machine's recordings. Returns whether any of them is still failing.
    private func summarize(_ report: RetryReport) -> Bool {
        let outcomes = report.outcomes
        guard !outcomes.isEmpty else {
            if report.busy.isEmpty { print("Nothing to retry.") }
            return false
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
        return failed > 0
    }

    private func describe(_ foreign: [JournalEntry]) {
        print("")
        print("Unfinished recordings from another machine or an older voxmd, left alone:")
        for entry in foreign {
            print("  \(entry.id)  \(entry.createdAt.formatted(.iso8601))")
        }
        print("If the machine that made one will not finish it, take it over with: voxmd retry --adopt <id>")
    }
}

struct AdoptNotes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "adopt-notes",
        abstract: "Give the notes written before output.machine_name was set this machine's name.",
        discussion: """
            Renames todos.md to todos.<name>.md, and likewise for the other files, so old and new notes are in \
            one file. The content is not changed. Run it on one machine only: the others see the files move \
            through the sync service. A file whose new name already exists is left alone.
            """
    )

    @OptionGroup var options: ConfigOptions

    func run() async throws {
        let runtime = Runtime(config: try options.load())
        let results: [MarkdownStore.Adoption]
        do {
            results = try await runtime.store.adoptSharedFiles()
        } catch {
            printError("Could not adopt the notes: \(error)")
            throw ExitCode.failure
        }

        if results.isEmpty { print("Nothing to adopt: there are no shared note files.") }
        var skipped = false
        for result in results {
            if result.moved {
                print("\(result.from) -> \(result.to)")
            } else {
                skipped = true
                printError("\(result.from) kept: \(result.to) exists already. Merge the two by hand.")
            }
        }
        if skipped { throw ExitCode.failure }
    }
}
