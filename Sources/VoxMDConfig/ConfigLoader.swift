import Foundation
import TOMLKit

public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case notFound(path: String)
    case unreadable(path: String, reason: String)
    case parse(String)
    case invalid([String])

    public var description: String {
        switch self {
        case .notFound(let path):
            "No config file at \(path). Create one with `voxmd config init`."
        case .unreadable(let path, let reason):
            "Could not read \(path): \(reason)"
        case .parse(let message):
            "Invalid config file: \(message)"
        case .invalid(let problems):
            "Invalid configuration:\n" + problems.map { "  - \($0)" }.joined(separator: "\n")
        }
    }
}

public enum ConfigLoader {
    public static func load(from url: URL) throws -> VoxMDConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ConfigError.notFound(path: url.path)
        }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ConfigError.unreadable(path: url.path, reason: "\(error)")
        }
        return try parse(text)
    }

    public static func parse(_ text: String) throws -> VoxMDConfig {
        let config: VoxMDConfig
        do {
            config = try TOMLDecoder().decode(VoxMDConfig.self, from: text)
        } catch {
            throw ConfigError.parse("\(error)")
        }
        try validate(config)
        return config
    }

    public static func validate(_ config: VoxMDConfig) throws {
        var problems: [String] = []

        if config.hotkey.key.trimmingCharacters(in: .whitespaces).isEmpty {
            problems.append("hotkey.key must not be empty")
        }
        let trigger = config.hotkey.portalTrigger
        if !trigger.isEmpty, trigger.wholeMatch(of: /(?:(?:CTRL|ALT|SHIFT|NUM|LOGO)\+)*[A-Za-z0-9_]+/) == nil {
            problems.append(
                "hotkey.portal_trigger must be a key name, optionally after CTRL+, ALT+, SHIFT+, NUM+ or LOGO+, "
                    + "such as \"CTRL+ALT+space\" or \"F13\""
            )
        }
        if config.hotkey.minHoldMs < 0 {
            problems.append("hotkey.min_hold_ms must be 0 or more")
        }
        if config.hotkey.maxRecordSeconds <= 0 {
            problems.append("hotkey.max_record_seconds must be greater than 0")
        } else if config.hotkey.minHoldMs >= config.hotkey.maxRecordSeconds * 1000 {
            problems.append("hotkey.min_hold_ms must be shorter than hotkey.max_record_seconds")
        }
        if !(-120.0...0.0).contains(config.audio.silenceThresholdDB) {
            problems.append("audio.silence_threshold_db must be between -120 and 0")
        }
        if !(0.0...1.0).contains(config.whisper.vadThreshold) {
            problems.append("whisper.vad_threshold must be between 0 and 1")
        }
        if config.whisper.vadMinSpeechMs < 0 || config.whisper.vadMinSilenceMs < 0 || config.whisper.vadSpeechPadMs < 0 {
            problems.append("whisper.vad_min_speech_ms, vad_min_silence_ms and vad_speech_pad_ms must be 0 or more")
        }
        if config.whisper.language.trimmingCharacters(in: .whitespaces).isEmpty {
            problems.append("whisper.language must be \"auto\" or a language code such as \"en\"")
        }
        if !isHTTPURL(config.llm.baseURL) {
            problems.append("llm.base_url must be an http(s) URL, got \"\(config.llm.baseURL)\"")
        }
        if config.whisper.backend == .remote {
            if !isHTTPURL(config.whisper.remoteBaseURL) {
                problems.append("whisper.remote_base_url must be an http(s) URL, got \"\(config.whisper.remoteBaseURL)\"")
            }
            if config.whisper.remoteModel.trimmingCharacters(in: .whitespaces).isEmpty {
                problems.append("whisper.remote_model must not be empty")
            }
        }
        for (key, name) in [("llm.api_key_secret", config.llm.apiKeySecret), ("whisper.remote_api_key_secret", config.whisper.remoteApiKeySecret)]
        where !name.isEmpty && !isSecretName(name) {
            problems.append("\(key) may only contain letters, digits, \".\", \"_\" and \"-\", up to 64 characters")
        }
        if config.llm.model.trimmingCharacters(in: .whitespaces).isEmpty {
            problems.append("llm.model must not be empty")
        }
        if !(0...2).contains(config.llm.temperature) {
            problems.append("llm.temperature must be between 0 and 2")
        }
        if config.llm.timeoutSeconds <= 0 {
            problems.append("llm.timeout_seconds must be greater than 0")
        }
        let socket = config.control.socketPath
        if !socket.isEmpty, !socket.hasPrefix("/"), !socket.hasPrefix("~/") {
            problems.append("control.socket_path must be an absolute path (or start with ~/), or empty")
        }
        let files = [config.output.todos, config.output.ideas, config.output.techNotes]
        if files.contains(where: { $0.isEmpty || $0.contains("/") }) {
            problems.append("output file names must be non-empty and must not contain \"/\"")
        } else if Set(files).count != files.count {
            problems.append("output.todos, output.ideas and output.tech_notes must be different files")
        }
        let name = config.output.machineName
        if !name.isEmpty, name.count > 32 || !name.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == "_") }) {
            problems.append("output.machine_name may only contain a-z, 0-9, \"-\" and \"_\", up to 32 characters")
        }
        if config.output.keepAudioDays < 0 {
            problems.append("output.keep_audio_days must be 0 or more")
        }

        if !problems.isEmpty { throw ConfigError.invalid(problems) }
    }

    /// Keep in step with `SecretName.isValid` in VoxMDPlatform, which guards the stores themselves.
    private static func isSecretName(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count)
            && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2E || $0 == 0x5F || $0 == 0x2D }
    }

    private static func isHTTPURL(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && url.host?.isEmpty == false
    }

    /// A commented config file listing every key with its default value.
    public static func exampleTOML(for config: VoxMDConfig = .default) -> String {
        func quoted(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return """
        # voxmd configuration. Every key is optional; the values below are the defaults.

        [hotkey]
        # macOS: "right_option", "f13", ...   Linux: evdev names such as "KEY_RIGHTALT", "KEY_F13" (macOS names work too)
        key = \(quoted(config.hotkey.key))
        min_hold_ms = \(config.hotkey.minHoldMs)             # shorter presses are ignored as accidental
        max_record_seconds = \(config.hotkey.maxRecordSeconds)      # recording stops automatically after this
        # Linux: "evdev" reads the keyboards (needs the `input` group). "portal" lets the desktop watch a global
        # shortcut instead (GNOME 48+, KDE Plasma, Hyprland).
        backend = \(quoted(config.hotkey.backend.rawValue))
        portal_trigger = \(quoted(config.hotkey.portalTrigger))           # suggestion for the desktop, e.g. "CTRL+ALT+space"

        [audio]
        device = \(quoted(config.audio.device))
        # Recordings whose loudest sample is quieter than this (dB, full scale = 0) are not transcribed, because
        # speech models make up text over silence. -120 only catches digital silence, e.g. a blocked microphone.
        silence_threshold_db = \(config.audio.silenceThresholdDB)

        [whisper]
        backend = \(quoted(config.whisper.backend.rawValue))                 # "local" | "remote"
        model_path = \(quoted(config.whisper.modelPath))
        language = \(quoted(config.whisper.language))                 # "auto" or a code such as "en", "tr"
        vad = \(config.whisper.vad)                          # trim silence; needs vad_model_path
        vad_model_path = \(quoted(config.whisper.vadModelPath))             # ggml Silero VAD model
        vad_threshold = \(config.whisper.vadThreshold)                   # speech probability needed, 0...1; higher cuts more noise
        vad_min_speech_ms = \(config.whisper.vadMinSpeechMs)              # shorter sounds are not speech
        vad_min_silence_ms = \(config.whisper.vadMinSilenceMs)             # a pause must last this long to end a segment
        vad_speech_pad_ms = \(config.whisper.vadSpeechPadMs)               # audio kept around each segment
        initial_prompt = \(quoted(config.whisper.initialPrompt))             # vocabulary hint, e.g. "Swift, Kubernetes"
        # Used when backend = "remote". The recording is uploaded to this server.
        remote_base_url = \(quoted(config.whisper.remoteBaseURL))
        remote_model = \(quoted(config.whisper.remoteModel))
        remote_api_key_env = \(quoted(config.whisper.remoteApiKeyEnv))
        remote_api_key_secret = \(quoted(config.whisper.remoteApiKeySecret))   # or a stored secret: voxmd secret set <name>

        [llm]
        base_url = \(quoted(config.llm.baseURL))   # any OpenAI-compatible endpoint
        model = \(quoted(config.llm.model))
        api_key_env = \(quoted(config.llm.apiKeyEnv))               # name of the environment variable holding the key
        # Or keep the key in the Keychain (macOS) / Secret Service (Linux): `voxmd secret set <name>`, then put that
        # name here. The environment variable wins when both are set.
        api_key_secret = \(quoted(config.llm.apiKeySecret))
        temperature = \(config.llm.temperature)
        timeout_seconds = \(config.llm.timeoutSeconds)

        [feedback]
        sounds = \(config.feedback.sounds)                      # short cues when recording starts, stops, and for the result
        notifications = \(config.feedback.notifications)               # a desktop notification with the result
        menu_bar = \(config.feedback.menuBar)                      # macOS: a menu-bar icon with the recording state

        [control]
        # Where `voxmd record start|stop|toggle` reaches the daemon. Empty: $XDG_RUNTIME_DIR/voxmd.sock, or a per-user
        # file in the temporary directory.
        socket_path = \(quoted(config.control.socketPath))

        [output]
        root = \(quoted(config.output.root))
        todos = \(quoted(config.output.todos))
        ideas = \(quoted(config.output.ideas))
        tech_notes = \(quoted(config.output.techNotes))
        todos_heading = \(quoted(config.output.todosHeading))
        ideas_heading = \(quoted(config.output.ideasHeading))
        tech_notes_heading = \(quoted(config.output.techNotesHeading))
        keep_audio_days = \(config.output.keepAudioDays)
        # Synced folder (iCloud, Dropbox)? Give every machine its own name, e.g. "macbook" or "desktop". Notes then
        # go to todos.<name>.md and so on, so two machines never edit the same file. Empty: shared files.
        machine_name = \(quoted(config.output.machineName))

        """
    }
}
