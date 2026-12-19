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

        do {
            let spec = try parseHotkey(config)
            report(.ok, "hotkey: \(spec.name)")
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
        #endif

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
        case .remote:
            let (level, message) = await checkReachable(config.whisper.remoteBaseURL, name: "whisper server")
            report(level, message)
        }

        let (llmLevel, llmMessage) = await checkReachable(config.llm.baseURL, name: "LLM server")
        report(llmLevel, llmMessage)
        if ProcessInfo.processInfo.environment[config.llm.apiKeyEnv] == nil {
            report(.warning, "\(config.llm.apiKeyEnv) is not set in this shell. Fine for a local server; hosted ones need it, and a launchd job needs `launchctl setenv \(config.llm.apiKeyEnv) <key>`.")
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
