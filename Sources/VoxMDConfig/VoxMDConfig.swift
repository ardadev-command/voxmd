import Foundation

/// User configuration. Every key is optional in the TOML file; missing keys use the defaults below.
public struct VoxMDConfig: Codable, Sendable, Equatable {
    public var hotkey = Hotkey()
    public var audio = Audio()
    public var whisper = Whisper()
    public var llm = LLM()
    public var output = Output()
    public var feedback = Feedback()
    public var control = Control()

    public init() {}

    public static let `default` = VoxMDConfig()

    enum CodingKeys: String, CodingKey { case hotkey, audio, whisper, llm, output, feedback, control }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try c.value(.hotkey, default: Hotkey())
        audio = try c.value(.audio, default: Audio())
        whisper = try c.value(.whisper, default: Whisper())
        llm = try c.value(.llm, default: LLM())
        output = try c.value(.output, default: Output())
        feedback = try c.value(.feedback, default: Feedback())
        control = try c.value(.control, default: Control())
    }

    // MARK: - Sections

    public struct Hotkey: Codable, Sendable, Equatable {
        public enum Backend: String, Codable, Sendable, Equatable {
            /// Read the keyboard devices (`/dev/input`).
            case evdev
            /// Let the desktop watch a global shortcut (XDG GlobalShortcuts portal).
            case portal
        }

        /// macOS: `right_option`, `f13`, ... Linux: evdev names such as `KEY_RIGHTALT` (the macOS names work too).
        public var key: String = Platform.current.defaultHotkey
        public var minHoldMs: Int = 300
        public var maxRecordSeconds: Int = 120
        /// Linux only: who watches the key.
        public var backend: Backend = .evdev
        /// Linux with the portal: the keys to suggest to the desktop, such as `CTRL+ALT+space`. Empty suggests
        /// `key` when it is a function key, and nothing otherwise.
        public var portalTrigger: String = ""

        public init() {}

        enum CodingKeys: String, CodingKey {
            case key
            case minHoldMs = "min_hold_ms"
            case maxRecordSeconds = "max_record_seconds"
            case backend
            case portalTrigger = "portal_trigger"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.value(.key, default: key)
            minHoldMs = try c.value(.minHoldMs, default: minHoldMs)
            maxRecordSeconds = try c.value(.maxRecordSeconds, default: maxRecordSeconds)
            backend = try c.value(.backend, default: backend)
            portalTrigger = try c.value(.portalTrigger, default: portalTrigger)
        }
    }

    public struct Audio: Codable, Sendable, Equatable {
        public var device: String = "default"
        /// A recording whose loudest sample is quieter than this (in dB relative to full scale) is filed as
        /// empty without being transcribed: speech models invent text over silence. `-120` only catches
        /// digital silence, such as a microphone that macOS has blocked.
        public var silenceThresholdDB: Double = -60

        public init() {}

        enum CodingKeys: String, CodingKey {
            case device
            case silenceThresholdDB = "silence_threshold_db"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            device = try c.value(.device, default: device)
            silenceThresholdDB = try c.flexibleDouble(.silenceThresholdDB, default: silenceThresholdDB)
        }
    }

    public struct Whisper: Codable, Sendable, Equatable {
        public enum Backend: String, Codable, Sendable, Equatable {
            case local
            case remote
        }

        public var backend: Backend = .local
        public var modelPath: String = Platform.current.defaultModelPath
        /// ISO language code, or `auto` for detection.
        public var language: String = "auto"
        public var vad: Bool = true
        /// ggml Silero VAD model. VAD stays off while this is empty.
        public var vadModelPath: String = ""
        /// Speech probability above which a stretch of audio counts as speech (0...1). Higher cuts more noise
        /// but may clip quiet speech.
        public var vadThreshold: Double = 0.5
        /// Sounds shorter than this are not speech (clicks, breaths).
        public var vadMinSpeechMs: Int = 250
        /// A pause has to last this long before speech is considered over; shorter ones stay inside the segment.
        public var vadMinSilenceMs: Int = 100
        /// Audio kept before and after each speech segment, so word edges are not cut.
        public var vadSpeechPadMs: Int = 30
        /// Vocabulary hint (project names, jargon).
        public var initialPrompt: String = ""
        /// Settings for `backend = "remote"`.
        public var remoteBaseURL: String = "http://localhost:8080/v1"
        public var remoteModel: String = "whisper-1"
        public var remoteApiKeyEnv: String = "VOXMD_STT_API_KEY"
        /// Name of a secret in the Keychain / Secret Service (`voxmd secret set <name>`), used when the
        /// environment variable is not set. Empty: no stored secret.
        public var remoteApiKeySecret: String = ""

        public init() {}

        enum CodingKeys: String, CodingKey {
            case backend
            case modelPath = "model_path"
            case language, vad
            case vadModelPath = "vad_model_path"
            case vadThreshold = "vad_threshold"
            case vadMinSpeechMs = "vad_min_speech_ms"
            case vadMinSilenceMs = "vad_min_silence_ms"
            case vadSpeechPadMs = "vad_speech_pad_ms"
            case initialPrompt = "initial_prompt"
            case remoteBaseURL = "remote_base_url"
            case remoteModel = "remote_model"
            case remoteApiKeyEnv = "remote_api_key_env"
            case remoteApiKeySecret = "remote_api_key_secret"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            backend = try c.value(.backend, default: backend)
            modelPath = try c.value(.modelPath, default: modelPath)
            language = try c.value(.language, default: language)
            vad = try c.value(.vad, default: vad)
            vadModelPath = try c.value(.vadModelPath, default: vadModelPath)
            vadThreshold = try c.flexibleDouble(.vadThreshold, default: vadThreshold)
            vadMinSpeechMs = try c.value(.vadMinSpeechMs, default: vadMinSpeechMs)
            vadMinSilenceMs = try c.value(.vadMinSilenceMs, default: vadMinSilenceMs)
            vadSpeechPadMs = try c.value(.vadSpeechPadMs, default: vadSpeechPadMs)
            initialPrompt = try c.value(.initialPrompt, default: initialPrompt)
            remoteBaseURL = try c.value(.remoteBaseURL, default: remoteBaseURL)
            remoteModel = try c.value(.remoteModel, default: remoteModel)
            remoteApiKeyEnv = try c.value(.remoteApiKeyEnv, default: remoteApiKeyEnv)
            remoteApiKeySecret = try c.value(.remoteApiKeySecret, default: remoteApiKeySecret)
        }
    }

    public struct LLM: Codable, Sendable, Equatable {
        public var baseURL: String = "http://localhost:11434/v1"
        public var model: String = "qwen3:8b"
        /// Name of the environment variable holding the API key; the key itself is never stored here.
        public var apiKeyEnv: String = "VOXMD_API_KEY"
        /// Name of a secret in the Keychain / Secret Service (`voxmd secret set <name>`), used when the
        /// environment variable is not set. Empty: no stored secret.
        public var apiKeySecret: String = ""
        public var temperature: Double = 0.2
        public var timeoutSeconds: Int = 60

        public init() {}

        enum CodingKeys: String, CodingKey {
            case baseURL = "base_url"
            case model
            case apiKeyEnv = "api_key_env"
            case apiKeySecret = "api_key_secret"
            case temperature
            case timeoutSeconds = "timeout_seconds"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            baseURL = try c.value(.baseURL, default: baseURL)
            model = try c.value(.model, default: model)
            apiKeyEnv = try c.value(.apiKeyEnv, default: apiKeyEnv)
            apiKeySecret = try c.value(.apiKeySecret, default: apiKeySecret)
            temperature = try c.flexibleDouble(.temperature, default: temperature)
            timeoutSeconds = try c.value(.timeoutSeconds, default: timeoutSeconds)
        }
    }

    public struct Feedback: Codable, Sendable, Equatable {
        /// Short sounds when recording starts and stops and when notes were saved or something failed.
        public var sounds: Bool = true
        /// A desktop notification with the result of each recording.
        public var notifications: Bool = true
        /// A menu-bar icon showing whether voxmd is recording or filing notes. macOS only; ignored elsewhere.
        public var menuBar: Bool = true

        public init() {}

        enum CodingKeys: String, CodingKey {
            case sounds, notifications
            case menuBar = "menu_bar"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sounds = try c.value(.sounds, default: sounds)
            notifications = try c.value(.notifications, default: notifications)
            menuBar = try c.value(.menuBar, default: menuBar)
        }
    }

    public struct Control: Codable, Sendable, Equatable {
        /// Unix socket `voxmd record start|stop|toggle` talks to. Empty: `$XDG_RUNTIME_DIR/voxmd.sock`, or a
        /// per-user file in the temporary directory.
        public var socketPath: String = ""

        public init() {}

        enum CodingKeys: String, CodingKey { case socketPath = "socket_path" }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            socketPath = try c.value(.socketPath, default: socketPath)
        }
    }

    public struct Output: Codable, Sendable, Equatable {
        public var root: String = "~/Documents/VoxMD"
        public var todos: String = "todos.md"
        public var ideas: String = "project-ideas.md"
        public var techNotes: String = "tech-notes.md"
        public var todosHeading: String = "To-dos"
        public var ideasHeading: String = "Project Ideas"
        public var techNotesHeading: String = "Tech Notes"
        public var keepAudioDays: Int = 7
        /// Set a different name on every machine that shares `root` through a sync service. Notes then go to
        /// `todos.<name>.md` and so on, so no file is written from two machines. Empty: one shared set of files.
        public var machineName: String = ""

        public init() {}

        enum CodingKeys: String, CodingKey {
            case root, todos, ideas
            case machineName = "machine_name"
            case techNotes = "tech_notes"
            case todosHeading = "todos_heading"
            case ideasHeading = "ideas_heading"
            case techNotesHeading = "tech_notes_heading"
            case keepAudioDays = "keep_audio_days"
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            root = try c.value(.root, default: root)
            todos = try c.value(.todos, default: todos)
            ideas = try c.value(.ideas, default: ideas)
            techNotes = try c.value(.techNotes, default: techNotes)
            todosHeading = try c.value(.todosHeading, default: todosHeading)
            ideasHeading = try c.value(.ideasHeading, default: ideasHeading)
            techNotesHeading = try c.value(.techNotesHeading, default: techNotesHeading)
            keepAudioDays = try c.value(.keepAudioDays, default: keepAudioDays)
            machineName = try c.value(.machineName, default: machineName)
        }
    }
}

extension KeyedDecodingContainer {
    /// Decodes a value, falling back to `fallback` when the key is absent.
    func value<T: Decodable>(_ key: Key, default fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}

extension KeyedDecodingContainer {
    /// Like `value`, but accepts a TOML integer (`temperature = 1`) for a floating-point setting.
    func flexibleDouble(_ key: Key, default fallback: Double) throws -> Double {
        guard contains(key) else { return fallback }
        if let double = try? decode(Double.self, forKey: key) { return double }
        return Double(try decode(Int.self, forKey: key))
    }
}
