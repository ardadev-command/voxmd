import ArgumentParser
import Foundation
import VoxMDAudio
import VoxMDConfig
import VoxMDCore
import VoxMDPlatform
import VoxMDWhisper

struct Run: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Listen for the hotkey: hold it, talk, release, and the notes are filed.",
        discussion: """
            Runs in the foreground until interrupted (Ctrl-C). To start it at login, use `voxmd service install`. \
            Recordings that could not be processed earlier are retried when it starts.
            """
    )

    @OptionGroup var options: ConfigOptions

    func run() async throws {
        let config = try options.load()
        if config.whisper.backend == .local, !WhisperTranscriber.isAvailable {
            throw ValidationError(TranscriptionError.localBackendUnavailable.description)
        }
        let hotkey = try parseHotkey(config)

        #if os(macOS)
        await Permissions.request()
        if Permissions.microphone() == .denied {
            printError("warning: microphone access is denied, so recordings will be silent or fail. \(Doctor.microphoneAdvice)")
        }
        #endif

        // On macOS the hotkey is the whole point, so a missing permission ends the run (launchd tries again).
        // On Linux the daemon is still useful without it: `voxmd record` drives it over the control socket.
        let monitor: (any HotkeyMonitor)?
        do {
            monitor = try hotkey.makeMonitor()
        } catch {
            #if os(macOS)
            throw ValidationError("\(error)")
            #else
            printError("warning: the hotkey is off: \(error)")
            monitor = nil
            #endif
        }

        let runtime = Runtime(config: config)
        if let hint = runtime.syncHint { printError(hint) }
        #if os(macOS)
        let notifier: any Notifier = MacNotifier(sounds: config.feedback.sounds, notifications: config.feedback.notifications)
        #else
        let notifier: any Notifier = LinuxNotifier(sounds: config.feedback.sounds, notifications: config.feedback.notifications)
        #endif
        // Results also go to the menu-bar icon, which is built once the coordinator exists.
        let (results, resultsIn) = AsyncStream.makeStream(of: NotifierEvent.self)
        let observed = ObservingNotifier(notifier) { resultsIn.yield($0) }
        let coordinator = Coordinator(
            recorder: MiniaudioRecorder(deviceName: config.audio.device, maximumSeconds: config.hotkey.maxRecordSeconds + 5),
            pipeline: runtime.pipeline,
            notifier: observed,
            settings: CoordinatorSettings(
                minimumHold: Double(config.hotkey.minHoldMs) / 1000,
                maximumRecording: Double(config.hotkey.maxRecordSeconds)
            )
        )

        let socketPath = controlSocketPath(config)
        let server: ControlServer
        do {
            server = try ControlServer(path: socketPath) { await Self.answer($0, coordinator: coordinator) }
        } catch {
            throw ValidationError("control socket: \(error)")
        }
        server.start()

        // SIGINT, SIGTERM and "Quit" in the menu finish the recording in progress and the queue, then exit
        // cleanly. A clean exit is what tells launchd and systemd not to restart the daemon.
        let terminate: @Sendable () -> Void = {
            Task {
                server.stop()
                await coordinator.shutdown()
                await runtime.shutdown()
                Foundation.exit(0)
            }
        }
        let signalSources = [SIGINT, SIGTERM].map { signalNumber -> DispatchSourceSignal in
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { terminate() }
            source.resume()
            return source
        }

        #if os(macOS)
        if config.feedback.menuBar {
            await Self.showMenuBar(
                coordinator: coordinator, results: results, notesFolder: runtime.outputDirectory,
                hotkey: hotkey.name, terminate: terminate
            )
        }
        #endif

        if monitor != nil {
            printNow("voxmd is listening. Hold \(hotkey.name) to talk; release to file the notes. Ctrl-C quits.")
        } else {
            printNow("voxmd is listening on \(socketPath) only. Use `voxmd record toggle`. Ctrl-C quits.")
        }
        Task { await retryEarlierRecordings(runtime) }
        // Without a hotkey the stream never yields and never ends, which keeps the daemon alive for the socket.
        await coordinator.run(monitor?.events() ?? AsyncStream<HotkeyEvent> { _ in })
        // The sources must outlive the loop above: an optimized build releases a value after its last use, and a
        // released source silently stops handling its signal, so SIGTERM would no longer stop the daemon.
        withExtendedLifetime(signalSources) {}
    }

    #if os(macOS)
    /// Puts the status icon in the menu bar and keeps it in step with the coordinator.
    private static func showMenuBar(
        coordinator: Coordinator,
        results: AsyncStream<NotifierEvent>,
        notesFolder: URL,
        hotkey: String,
        terminate: @escaping @Sendable () -> Void
    ) async {
        let menuBar = await MainActor.run {
            MenuBarController(
                notesFolder: notesFolder,
                hotkey: hotkey,
                onToggle: { Task { _ = await Run.answer(.toggle, coordinator: coordinator) } },
                onQuit: terminate
            )
        }
        Task {
            for await activity in await coordinator.activityUpdates() { menuBar.update(activity) }
        }
        Task {
            for await event in results {
                if let text = FeedbackPlan(for: event).notification { menuBar.showResult(text) }
            }
        }
    }
    #endif

    /// What the control socket answers for each command.
    static func answer(_ command: ControlCommand, coordinator: Coordinator) async -> ControlReply {
        func start() async -> ControlReply {
            if await coordinator.isRecording { return ControlReply(ok: false, message: "already recording") }
            return await coordinator.startRecording()
                ? ControlReply(ok: true, message: "recording")
                : ControlReply(ok: false, message: "could not start recording; check the microphone")
        }
        func stop() async -> ControlReply {
            await coordinator.stopRecording()
                ? ControlReply(ok: true, message: "stopped; the notes are being filed")
                : ControlReply(ok: false, message: "not recording")
        }
        switch command {
        case .start: return await start()
        case .stop: return await stop()
        case .toggle: return await coordinator.isRecording ? await stop() : await start()
        case .status: return ControlReply(ok: true, message: await coordinator.isRecording ? "recording" : "idle")
        }
    }

    private func retryEarlierRecordings(_ runtime: Runtime) async {
        do {
            let report = try await runtime.pipeline.retryPending()
            guard !report.outcomes.isEmpty else { return }
            printNow("Retried \(report.outcomes.count) earlier recording(s).")
        } catch {
            printError("warning: could not retry earlier recordings: \(error)")
        }
    }
}
