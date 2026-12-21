import ArgumentParser
import Foundation
import VoxMDAudio
import VoxMDConfig
import VoxMDPlatform
import VoxMDWhisper
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct Doctor: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check that everything live recording needs is in place.",
        discussion: "Exits with a failure status if any check fails. Warnings do not."
    )

    static let microphoneAdvice =
        "Allow the app you run voxmd from (for example Terminal) in System Settings > Privacy & Security > Microphone."

    @OptionGroup var options: ConfigOptions

    private enum Level: String {
        case ok = "ok  "
        case warning = "warn"
        case failure = "FAIL"
    }

    func run() async throws {
        var failed = false
        func report(_ level: Level, _ message: String) {
            print("[\(level.rawValue)] \(message)")
            if level == .failure { failed = true }
        }

        let config: VoxMDConfig
        do {
            config = try options.load()
            report(.ok, "config: \(options.url.path)\(FileManager.default.fileExists(atPath: options.url.path) ? "" : " (not found, using defaults)")")
        } catch {
            report(.failure, "config: \(error)")
            throw ExitCode.failure
        }

        var hotkey: ConfiguredHotkey?
        do {
            hotkey = try parseHotkey(config)
            report(.ok, "hotkey: \(hotkey!.name)")
        } catch {
            report(.failure, "\(error)")
        }

        #if os(macOS)
        switch Permissions.inputMonitoring() {
        case .granted: report(.ok, "Input Monitoring: allowed")
        default:
            report(.failure, "Input Monitoring: not allowed. Allow the app you run voxmd from in System Settings > Privacy & Security > Input Monitoring.")
        }
        switch Permissions.microphone() {
        case .granted: report(.ok, "Microphone: allowed")
        case .notDetermined: report(.warning, "Microphone: not asked yet; macOS asks on the first recording (or when `voxmd run` starts).")
        case .denied: report(.failure, "Microphone: denied. \(Self.microphoneAdvice)")
        }
        #elseif os(Linux)
        if let hotkey, hotkey.backend == .portal {
            do {
                let version = try PortalHotkeyMonitor.portalVersion()
                report(.ok, "portal: global shortcuts available (version \(version))")
            } catch {
                report(.failure, "portal: \(error)")
            }
            let desktopEntry = PortalDesktopEntry.url()
            if FileManager.default.fileExists(atPath: desktopEntry.path) {
                report(.ok, "portal: \(desktopEntry.path)")
            } else {
                report(.warning, "portal: \(desktopEntry.path) is not there yet; `voxmd run` writes it")
            }
        } else if let hotkey {
            let scan = EvdevDevices.scan(key: hotkey.key)
            if scan.directoryMissing {
                report(.failure, "input: \(EvdevDevices.defaultDirectory) does not exist, so the hotkey cannot work here. `voxmd record toggle` still does.")
            } else if let keyboard = scan.keyboards.first {
                let names = scan.keyboards.map(\.name).joined(separator: ", ")
                report(.ok, "input: \(scan.keyboards.count) device(s) offer \(hotkey.name): \(names)")
                _ = keyboard
            } else if !scan.unreadable.isEmpty {
                report(.failure, "input: \(HotkeyError.noInputAccess(directory: EvdevDevices.defaultDirectory))")
            } else {
                report(.failure, "input: \(HotkeyError.noKeyboard(key: hotkey.name, directory: EvdevDevices.defaultDirectory))")
            }
        }
        let helpers = LinuxNotifier.availability()
        if config.feedback.notifications, !helpers.notifications {
            report(.warning, "feedback: notify-send is not installed (package libnotify-bin or libnotify), so there are no notifications.")
        }
        if config.feedback.sounds, !helpers.sounds {
            report(.warning, "feedback: canberra-gtk-play is not installed (package libcanberra-gtk3-module or libcanberra), so there are no sounds.")
        }
        if SystemControl.isAvailable() {
            let unit = FileManager.default.fileExists(atPath: SystemdUnit.unitURL().path)
            report(.ok, "service: systemd user manager found; unit \(unit ? "installed" : "not installed (voxmd service install)")")
        } else {
            report(.warning, "service: no systemd user manager here, so `voxmd service install` is unavailable.")
        }
        #endif

        let socketPath = controlSocketPath(config)
        switch try? ControlSocket.send(.status, to: socketPath, timeout: 5) {
        case let reply? where reply.ok:
            report(.ok, "daemon: running (\(reply.message)), control socket \(socketPath)")
        default:
            report(.warning, "daemon: not running (nothing listens on \(socketPath)); start it with `voxmd run` or `voxmd service install`")
        }

        let devices = MiniaudioRecorder.inputDeviceNames()
        if devices.isEmpty {
            report(.failure, "audio: no input devices found")
        } else if config.audio.device.lowercased() != "default",
                  !devices.contains(where: { $0.lowercased() == config.audio.device.lowercased() }) {
            report(.failure, "audio: no input device named \"\(config.audio.device)\". Available: \(devices.joined(separator: ", "))")
        } else {
            report(.ok, "audio: \(devices.count) input device(s): \(devices.joined(separator: ", "))")
        }

        switch config.whisper.backend {
        case .local:
            let model = ConfigPaths.expand(config.whisper.modelPath).path
            if !WhisperTranscriber.isAvailable {
                report(.failure, "whisper: this build has no local transcription. Rebuild with --traits Whisper, or set whisper.backend = \"remote\".")
            } else if FileManager.default.fileExists(atPath: model) {
                report(.ok, "whisper model: \(model)")
            } else {
                report(.failure, "whisper model: \(model) does not exist")
            }
            if config.whisper.vad {
                let vadModel = config.whisper.vadModelPath
                if vadModel.isEmpty {
                    report(.warning, "whisper VAD: whisper.vad is on but whisper.vad_model_path is empty, so silence is not trimmed.")
                } else if FileManager.default.fileExists(atPath: ConfigPaths.expand(vadModel).path) {
                    report(.ok, "whisper VAD model: \(ConfigPaths.expand(vadModel).path)")
                } else {
                    report(.failure, "whisper VAD model: \(ConfigPaths.expand(vadModel).path) does not exist")
                }
            }
        case .remote:
            let (level, message) = await checkReachable(config.whisper.remoteBaseURL, name: "whisper server")
            report(level, message)
        }

        let (llmLevel, llmMessage) = await checkReachable(config.llm.baseURL, name: "LLM server")
        report(llmLevel, llmMessage)
        if !config.llm.apiKeySecret.isEmpty, ProcessInfo.processInfo.environment[config.llm.apiKeyEnv]?.isEmpty != false {
            do {
                if try PlatformSecretStore.current().secret(named: config.llm.apiKeySecret) != nil {
                    report(.ok, "LLM API key: stored secret \"\(config.llm.apiKeySecret)\" found")
                } else {
                    report(.warning, "LLM API key: no secret named \"\(config.llm.apiKeySecret)\" is stored. Fine for a local server; otherwise run `voxmd secret set \(config.llm.apiKeySecret)`.")
                }
            } catch {
                report(.warning, "LLM API key: could not read the secret \"\(config.llm.apiKeySecret)\": \(error)")
            }
        } else if ProcessInfo.processInfo.environment[config.llm.apiKeyEnv] == nil {
            #if os(macOS)
            let serviceAdvice = "a launchd job needs `launchctl setenv \(config.llm.apiKeyEnv) <key>`"
            #else
            let serviceAdvice = "a systemd service reads it from \(ConfigPaths.configFile().deletingLastPathComponent().appendingPathComponent("environment").path)"
            #endif
            report(.warning, "\(config.llm.apiKeyEnv) is not set in this shell. Fine for a local server; hosted ones need it, and \(serviceAdvice). Or keep it in the system's secret store: `voxmd secret set <name>` and llm.api_key_secret.")
        }

        let root = ConfigPaths.expand(config.output.root)
        if FileManager.default.fileExists(atPath: root.path) {
            report(FileManager.default.isWritableFile(atPath: root.path) ? .ok : .failure, "notes folder: \(root.path)")
        } else {
            report(.warning, "notes folder: \(root.path) does not exist yet; it is created with the first note")
        }

        if failed { throw ExitCode.failure }
    }

    /// Any HTTP answer, even an error status, proves the server is there.
    private func checkReachable(_ baseURL: String, name: String) async -> (Level, String) {
        guard let url = URL(string: baseURL.hasSuffix("/") ? baseURL + "models" : baseURL + "/models") else {
            return (.failure, "\(name): invalid URL \(baseURL)")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (.ok, "\(name): \(baseURL) answered (HTTP \(status))")
        } catch {
            return (.failure, "\(name): \(baseURL) is not reachable (\(error.localizedDescription))")
        }
    }
}
