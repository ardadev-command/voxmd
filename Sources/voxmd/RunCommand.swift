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
        #if os(macOS)
        let config = try options.load()
        if config.whisper.backend == .local, !WhisperTranscriber.isAvailable {
            throw ValidationError(TranscriptionError.localBackendUnavailable.description)
        }
        let spec = try parseHotkey(config)

        await Permissions.request()
        let monitor: MacHotkeyMonitor
        do {
            monitor = try MacHotkeyMonitor(spec: spec)
        } catch {
            throw ValidationError("\(error)")
        }
        if Permissions.microphone() == .denied {
            printError("warning: microphone access is denied, so recordings will be silent or fail. \(Doctor.microphoneAdvice)")
        }

        let runtime = Runtime(config: config)
        if let hint = runtime.syncHint { printError(hint) }
        let notifier = MacNotifier(sounds: config.feedback.sounds, notifications: config.feedback.notifications)
        let coordinator = Coordinator(
            recorder: MiniaudioRecorder(deviceName: config.audio.device, maximumSeconds: config.hotkey.maxRecordSeconds + 5),
            pipeline: runtime.pipeline,
            notifier: notifier,
            settings: CoordinatorSettings(
                minimumHold: Double(config.hotkey.minHoldMs) / 1000,
                maximumRecording: Double(config.hotkey.maxRecordSeconds)
            )
        )

        // SIGINT and SIGTERM finish the recording in progress and the queue, then exit cleanly. A clean exit
        // is what tells launchd not to restart the daemon.
        let signalSources = [SIGINT, SIGTERM].map { signalNumber -> DispatchSourceSignal in
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                Task {
                    await coordinator.shutdown()
                    await runtime.shutdown()
                    Foundation.exit(0)
                }
            }
            source.resume()
            return source
        }
        _ = signalSources

        print("voxmd is listening. Hold \(spec.name) to talk; release to file the notes. Ctrl-C quits.")
        Task { await retryEarlierRecordings(runtime) }
        await coordinator.run(monitor.events())
        #else
        throw ValidationError("voxmd run is not available on this platform yet. Use `voxmd transcribe <file.wav>`.")
        #endif
    }

    private func retryEarlierRecordings(_ runtime: Runtime) async {
        do {
            let report = try await runtime.pipeline.retryPending()
            guard !report.outcomes.isEmpty else { return }
            print("Retried \(report.outcomes.count) earlier recording(s).")
        } catch {
            printError("warning: could not retry earlier recordings: \(error)")
        }
    }
}

/// Parses `hotkey.key`, turning a bad value into a message that names the config key.
func parseHotkey(_ config: VoxMDConfig) throws -> HotkeySpec {
    do {
        return try HotkeySpec.parse(config.hotkey.key)
    } catch {
        throw ValidationError("hotkey.key: \(error)")
    }
}
