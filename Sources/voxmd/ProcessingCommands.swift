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
            Without arguments every unfinished recording of this machine is processed, oldest first. Name \
            one or more IDs to process only those, or use --list to see what is waiting and why, without \
            processing anything.

            If the notes folder is synced, unfinished recordings from other machines are listed, and can be \
            taken over with --adopt.
            """
    )

    @OptionGroup var options: ConfigOptions

    @Flag(name: .long, help: "Show the unfinished recordings and why they are waiting; process nothing.")
    var list = false

    @Option(
        name: .long,
        help: ArgumentHelp(
            "Take over an unfinished recording from another machine. Can be repeated.",
            discussion: "Only do this if that machine will not finish it itself, or the notes may be saved twice.",
            valueName: "id"
        )
    )
    var adopt: [String] = []

    @Argument(help: "Only process these recordings (IDs as shown by --list).")
    var ids: [String] = []

    func validate() throws {
        if list, !adopt.isEmpty || !ids.isEmpty {
            throw ValidationError("--list only shows recordings; it cannot be combined with IDs or --adopt.")
        }
    }

    func run() async throws {
        let config = try options.load()
        let runtime = Runtime(config: config)
        if list { return try await show(runtime) }

        if !ids.isEmpty, config.whisper.backend == .local, !WhisperTranscriber.isAvailable {
            await runtime.shutdown()
            throw ValidationError(TranscriptionError.localBackendUnavailable.description)
        }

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

            let own = try await runtime.pipeline.pendingEntries()
            let foreignNow = try await runtime.inbox.foreignPending()
            let unknown = ids.filter { id in !own.contains { $0.id == id } }
            if !unknown.isEmpty {
                await runtime.shutdown()
                for id in unknown {
                    let hint = foreignNow.contains { $0.id == id } ? " It belongs to another machine; take it over with --adopt \(id)." : ""
                    printError("\(id): not an unfinished recording of this machine.\(hint)")
                }
                printError("Run `voxmd retry --list` to see what is waiting.")
                throw ExitCode.failure
            }

            if !(ids.isEmpty ? own : own.filter { ids.contains($0.id) }).isEmpty {
                print("Processing \(ids.isEmpty ? own.count : ids.count) recording(s)...")
            }
            report = try await runtime.pipeline.retryPending(only: ids.isEmpty ? nil : Set(ids)) { id, outcome in
                print(Self.line(for: id, outcome))
            }
            foreign = try await runtime.inbox.foreignPending()
        } catch let code as ExitCode {
            throw code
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

    /// `--list`: what is waiting here and what belongs to other machines.
    private func show(_ runtime: Runtime) async throws {
        let own: [JournalEntry]
        let foreign: [JournalEntry]
        do {
            own = try await runtime.pipeline.pendingEntries()
            foreign = try await runtime.inbox.foreignPending()
        } catch {
            await runtime.shutdown()
            printError("Could not read the journal: \(error)")
            throw ExitCode.failure
        }
        await runtime.shutdown()

        let now = Date()
        if own.isEmpty {
            print("Nothing is waiting.")
        } else {
            print("Waiting on this machine (\(own.count)):")
            for entry in own { print(PendingListing.describe(entry, now: now)) }
            print("Process them with `voxmd retry`, or pick some: `voxmd retry <id>`.")
        }
        if !foreign.isEmpty { describe(foreign) }
        if let hint = runtime.syncHint { printError(hint) }
    }

    private static func line(for id: String, _ outcome: PipelineOutcome) -> String {
        switch outcome {
        case .stored(let count): "  \(id)  saved \(count) \(count == 1 ? "note" : "notes")"
        case .nothingToStore: "  \(id)  no notes in it"
        case .deferred(_, let message):
            "  \(id)  still waiting: \(message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message)"
        }
    }

    /// Prints the totals for this machine's recordings. Returns whether any of them is still failing.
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
            case .stored(let count): saved += count
            case .nothingToStore: empty += 1
            case .deferred: failed += 1
            }
        }
        print("Recordings: \(outcomes.count). Notes saved: \(saved). Without notes: \(empty). Still pending: \(failed).")
        if failed > 0 { print("See why with `voxmd retry --list`.") }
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
