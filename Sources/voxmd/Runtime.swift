import Foundation
import VoxMDConfig
import VoxMDCore
import VoxMDLLM
import VoxMDStore
import VoxMDWhisper

/// Wires the concrete implementations together according to the configuration.
struct Runtime {
    let pipeline: Pipeline
    let outputDirectory: URL
    let inbox: SharedInbox
    /// One line to show when the notes folder is evidently shared with other machines but `machine_name` is not set.
    let syncHint: String?

    private let journal: FileJournal
    /// Where entries were kept before the inbox was split per machine. Only pruned, never processed from.
    private let unownedJournal: FileJournal
    private let keepAudioDays: Int
    private let whisper: WhisperTranscriber?

    init(config: VoxMDConfig, environment: [String: String] = ProcessInfo.processInfo.environment) {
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
                vadModelPath: config.whisper.vad && !vadPath.isEmpty ? ConfigPaths.expand(vadPath).path : nil
            ))
            whisper = local
            transcriber = local
        case .remote:
            whisper = nil
            transcriber = RemoteTranscriber(settings: .init(
                baseURL: config.whisper.remoteBaseURL,
                model: config.whisper.remoteModel,
                apiKey: environment[config.whisper.remoteApiKeyEnv]
            ))
        }

        let organizer = OpenAICompatibleOrganizer(settings: .init(
            baseURL: config.llm.baseURL,
            model: config.llm.model,
            apiKey: environment[config.llm.apiKeyEnv],
            temperature: config.llm.temperature,
            timeoutSeconds: config.llm.timeoutSeconds
        ))

        let inbox = SharedInbox(directory: layout.inboxDirectory, machine: MachineID.current())
        let journal = FileJournal(directory: inbox.ownDirectory)
        self.inbox = inbox
        self.syncHint = config.output.machineName.isEmpty && !inbox.otherMachines().isEmpty
            ? "Note: other machines use this notes folder. Set output.machine_name in the config (a different one on each machine) "
                + "so that they do not edit the same files and trigger sync conflicts."
            : nil
        self.journal = journal
        self.unownedJournal = FileJournal(directory: layout.inboxDirectory)
        self.outputDirectory = layout.root
        self.keepAudioDays = config.output.keepAudioDays
        self.pipeline = Pipeline(
            transcriber: transcriber,
            organizer: organizer,
            store: MarkdownStore(layout: layout),
            journal: journal,
            hints: TranscriptionHints(
                language: config.whisper.language == "auto" ? nil : config.whisper.language,
                initialPrompt: config.whisper.initialPrompt.isEmpty ? nil : config.whisper.initialPrompt
            )
        )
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

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
