import Foundation
import VoxMDConfig
import VoxMDCore
import VoxMDLLM
import VoxMDPlatform
import VoxMDStore
import VoxMDWhisper

/// Wires the concrete implementations together according to the configuration.
struct Runtime {
    let pipeline: Pipeline
    let outputDirectory: URL
    let inbox: SharedInbox
    let store: MarkdownStore
    /// Things to tell the user about a notes folder that is shared with other machines, or nil.
    let syncHint: String?

    private let journal: FileJournal
    /// Where entries were kept before the inbox was split per machine. Only pruned, never processed from.
    private let unownedJournal: FileJournal
    private let keepAudioDays: Int
    private let whisper: WhisperTranscriber?

    init(
        config: VoxMDConfig,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        secrets: any SecretStore = PlatformSecretStore.current()
    ) {
        func key(env: String, secret: String) -> String? {
            SecretResolver.resolve(environmentVariable: env, secretName: secret, environment: environment, store: secrets) {
                printError("warning: \($0)")
            }
        }
        let layout = MarkdownLayout(
            root: ConfigPaths.expand(config.output.root),
            todos: .init(fileName: config.output.todos, heading: config.output.todosHeading),
            ideas: .init(fileName: config.output.ideas, heading: config.output.ideasHeading),
            techNotes: .init(fileName: config.output.techNotes, heading: config.output.techNotesHeading),
            machineName: config.output.machineName.isEmpty ? nil : config.output.machineName
        )

        let transcriber: any Transcriber
        switch config.whisper.backend {
        case .local:
            let vadPath = config.whisper.vadModelPath
            let local = WhisperTranscriber(settings: .init(
                modelPath: ConfigPaths.expand(config.whisper.modelPath).path,
                vadModelPath: config.whisper.vad && !vadPath.isEmpty ? ConfigPaths.expand(vadPath).path : nil,
                vad: .init(
                    threshold: Float(config.whisper.vadThreshold),
                    minSpeechMs: config.whisper.vadMinSpeechMs,
                    minSilenceMs: config.whisper.vadMinSilenceMs,
                    speechPadMs: config.whisper.vadSpeechPadMs
                )
            ))
            whisper = local
            transcriber = local
        case .remote:
            whisper = nil
            transcriber = RemoteTranscriber(settings: .init(
                baseURL: config.whisper.remoteBaseURL,
                model: config.whisper.remoteModel,
                apiKey: key(env: config.whisper.remoteApiKeyEnv, secret: config.whisper.remoteApiKeySecret)
            ))
        }

        let organizer = OpenAICompatibleOrganizer(settings: .init(
            baseURL: config.llm.baseURL,
            model: config.llm.model,
            apiKey: key(env: config.llm.apiKeyEnv, secret: config.llm.apiKeySecret),
            temperature: config.llm.temperature,
            timeoutSeconds: config.llm.timeoutSeconds
        ))

        let inbox = SharedInbox(directory: layout.inboxDirectory, machine: MachineID.current())
        let journal = FileJournal(directory: inbox.ownDirectory)
        self.inbox = inbox
        self.syncHint = Self.syncHint(
            layout: layout, hasName: !config.output.machineName.isEmpty, otherMachines: !inbox.otherMachines().isEmpty
        )
        self.journal = journal
        self.unownedJournal = FileJournal(directory: layout.inboxDirectory)
        self.outputDirectory = layout.root
        self.keepAudioDays = config.output.keepAudioDays
        let store = MarkdownStore(layout: layout)
        self.store = store
        self.pipeline = Pipeline(
            transcriber: transcriber,
            organizer: organizer,
            store: store,
            journal: journal,
            hints: TranscriptionHints(
                language: config.whisper.language == "auto" ? nil : config.whisper.language,
                initialPrompt: config.whisper.initialPrompt.isEmpty ? nil : config.whisper.initialPrompt
            ),
            silenceThresholdDB: config.audio.silenceThresholdDB
        )
    }

    private static func syncHint(layout: MarkdownLayout, hasName: Bool, otherMachines: Bool) -> String? {
        var lines: [String] = []
        if !hasName, otherMachines {
            lines.append(
                "Note: other machines use this notes folder. Set output.machine_name in the config (a different one on each "
                    + "machine) so that they do not edit the same files and trigger sync conflicts."
            )
        }
        if hasName, !layout.adoptableFiles().isEmpty {
            let files = layout.adoptableFiles().map { "\($0.from) -> \($0.to)" }.joined(separator: ", ")
            lines.append(
                "Note: notes from before machine_name was set are still in the shared files. "
                    + "voxmd adopt-notes renames them (\(files)). Run it on one machine only."
            )
        }
        let copies = layout.conflictedCopies()
        if !copies.isEmpty {
            lines.append(
                "Warning: the sync service found a file changed on two machines at once and kept both versions: "
                    + "\(copies.joined(separator: ", ")). Their notes are not written again, "
                    + "but compare the files and merge them by hand."
            )
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Releases the model and applies the audio retention setting. Call once, before exiting.
    func shutdown() async {
        await whisper?.unload()
        let cutoff = Date(timeIntervalSinceNow: -Double(keepAudioDays) * 86_400)
        do {
            try await journal.pruneAudio(createdBefore: cutoff)
            try await unownedJournal.pruneAudio(createdBefore: cutoff)
        } catch {
            printError("warning: could not delete old recordings: \(error)")
        }
    }
}

/// `print` for the daemon. A service's output goes to a log file or the journal, where stdio would hold the
/// line back until its buffer fills or the daemon exits.
func printNow(_ message: String) {
    print(message)
    fflush(nil)  // every stream: naming `stdout` is a concurrency error with Glibc
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
