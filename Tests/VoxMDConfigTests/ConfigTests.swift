import Foundation
import Testing
@testable import VoxMDConfig

@Suite struct ConfigTests {
    @Test func emptyFileYieldsDefaults() throws {
        #expect(try ConfigLoader.parse("") == .default)
    }

    @Test func overridesOnlyWhatIsPresent() throws {
        let config = try ConfigLoader.parse("""
        [whisper]
        language = "tr"
        vad = false

        [llm]
        base_url = "https://api.openai.com/v1"
        model = "gpt-4o-mini"
        temperature = 0.5

        [output]
        root = "/srv/notes"
        todos_heading = "Yapılacaklar"
        """)

        #expect(config.whisper.language == "tr")
        #expect(config.whisper.vad == false)
        #expect(config.whisper.backend == .local)          // untouched
        #expect(config.llm.baseURL == "https://api.openai.com/v1")
        #expect(config.llm.model == "gpt-4o-mini")
        #expect(config.llm.temperature == 0.5)
        #expect(config.llm.apiKeyEnv == "VOXMD_API_KEY")   // untouched
        #expect(config.output.root == "/srv/notes")
        #expect(config.output.todosHeading == "Yapılacaklar")
        #expect(config.output.ideasHeading == "Project Ideas")
        #expect(config.hotkey == VoxMDConfig.default.hotkey)
    }

    @Test func feedbackIsOnByDefaultAndCanBeSwitchedOff() throws {
        #expect(VoxMDConfig.default.feedback.sounds && VoxMDConfig.default.feedback.notifications)
        let quiet = try ConfigLoader.parse("[feedback]\nsounds = false")
        #expect(quiet.feedback.sounds == false)
        #expect(quiet.feedback.notifications == true)
        #expect(quiet.feedback.menuBar == true)
        #expect(try ConfigLoader.parse("[feedback]\nmenu_bar = false").feedback.menuBar == false)
    }

    @Test func vadAndSilenceSettingsHaveSensibleDefaultsAndCanBeTuned() throws {
        let defaults = VoxMDConfig.default
        #expect(defaults.whisper.vadThreshold == 0.5)
        #expect(defaults.whisper.vadMinSilenceMs == 100)
        #expect(defaults.audio.silenceThresholdDB == -60)

        let tuned = try ConfigLoader.parse("""
        [audio]
        silence_threshold_db = -50

        [whisper]
        vad_threshold = 1
        vad_min_speech_ms = 400
        vad_min_silence_ms = 700
        vad_speech_pad_ms = 120
        """)
        #expect(tuned.audio.silenceThresholdDB == -50)
        #expect(tuned.whisper.vadThreshold == 1)          // an integer is accepted for a float setting
        #expect(tuned.whisper.vadMinSpeechMs == 400)
        #expect(tuned.whisper.vadMinSilenceMs == 700)
        #expect(tuned.whisper.vadSpeechPadMs == 120)
    }

    @Test func rejectsOutOfRangeVadAndSilenceSettings() {
        for text in [
            "[audio]\nsilence_threshold_db = 3",
            "[audio]\nsilence_threshold_db = -200",
            "[whisper]\nvad_threshold = 1.5",
            "[whisper]\nvad_min_silence_ms = -1",
        ] {
            #expect(throws: ConfigError.self) { try ConfigLoader.parse(text) }
        }
    }

    @Test func theHotkeyCanBeLeftToTheDesktopPortal() throws {
        #expect(VoxMDConfig.default.hotkey.backend == .evdev)
        let config = try ConfigLoader.parse("""
            [hotkey]
            backend = "portal"
            portal_trigger = "CTRL+ALT+space"
            """)
        #expect(config.hotkey.backend == .portal)
        #expect(config.hotkey.portalTrigger == "CTRL+ALT+space")
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[hotkey]\nbackend = \"x11\"") }
    }

    @Test(arguments: ["Ctrl+space", "CTRL+", "CTRL + a", "<Control>space"])
    func rejectsATriggerInAnotherSyntax(_ trigger: String) {
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[hotkey]\nportal_trigger = \"\(trigger)\"") }
    }

    @Test func secretNamesAreOptionalAndChecked() throws {
        #expect(VoxMDConfig.default.llm.apiKeySecret.isEmpty && VoxMDConfig.default.whisper.remoteApiKeySecret.isEmpty)
        let config = try ConfigLoader.parse("[llm]\napi_key_secret = \"llm-key.1\"\n[whisper]\nremote_api_key_secret = \"stt\"")
        #expect(config.llm.apiKeySecret == "llm-key.1")
        #expect(config.whisper.remoteApiKeySecret == "stt")
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[llm]\napi_key_secret = \"a b\"") }
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[whisper]\nremote_api_key_secret = \"x;y\"") }
    }

    @Test func exampleFileMatchesTheDefaults() throws {
        #expect(try ConfigLoader.parse(ConfigLoader.exampleTOML()) == .default)
    }

    @Test func exampleFileRoundTripsCustomValues() throws {
        var custom = VoxMDConfig.default
        custom.llm.model = "llama \"3\""
        custom.whisper.initialPrompt = "Swift, SwiftPM"
        custom.output.keepAudioDays = 30
        #expect(try ConfigLoader.parse(ConfigLoader.exampleTOML(for: custom)) == custom)
    }

    @Test func machineNameIsOffByDefaultAndRestrictedToFileNameSafeCharacters() throws {
        #expect(VoxMDConfig.default.output.machineName == "")
        #expect(try ConfigLoader.parse("[output]\nmachine_name = \"mac-mini_2\"").output.machineName == "mac-mini_2")
        for bad in ["Mac", "a b", "a/b", "../x", "ünal", String(repeating: "a", count: 33)] {
            #expect(throws: ConfigError.self) { try ConfigLoader.parse("[output]\nmachine_name = \"\(bad)\"") }
        }
    }

    @Test func theControlSocketDefaultsToTheAutomaticLocation() throws {
        #expect(VoxMDConfig.default.control.socketPath == "")
        #expect(try ConfigLoader.parse("[control]\nsocket_path = \"/run/user/1000/v.sock\"").control.socketPath == "/run/user/1000/v.sock")
        #expect(try ConfigLoader.parse("[control]\nsocket_path = \"~/v.sock\"").control.socketPath == "~/v.sock")
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[control]\nsocket_path = \"relative/v.sock\"") }
    }

    @Test func acceptsAnIntegerForTheTemperature() throws {
        #expect(try ConfigLoader.parse("[llm]\ntemperature = 1").llm.temperature == 1.0)
        #expect(try ConfigLoader.parse("[llm]\ntemperature = 0").llm.temperature == 0.0)
    }

    @Test func rejectsATemperatureOutOfRange() {
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[llm]\ntemperature = 9") }
    }

    @Test func validatesTheRemoteURLOnlyForTheRemoteBackend() throws {
        _ = try ConfigLoader.parse("[whisper]\nremote_base_url = \"nope\"")
        #expect(throws: ConfigError.self) {
            try ConfigLoader.parse("[whisper]\nbackend = \"remote\"\nremote_base_url = \"nope\"")
        }
    }

    @Test func rejectsUnknownBackend() {
        #expect(throws: ConfigError.self) {
            try ConfigLoader.parse("[whisper]\nbackend = \"quantum\"")
        }
    }

    @Test func rejectsMalformedToml() {
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[whisper\nlanguage = ") }
    }

    @Test func reportsEveryProblemAtOnce() {
        do {
            _ = try ConfigLoader.parse("""
            [hotkey]
            min_hold_ms = 5000
            max_record_seconds = 2

            [llm]
            base_url = "ftp://example.com"
            temperature = 3.5

            [output]
            todos = "notes.md"
            ideas = "notes.md"
            """)
            Issue.record("expected validation to fail")
        } catch let ConfigError.invalid(problems) {
            #expect(problems.count == 4)
            #expect(problems.contains { $0.contains("min_hold_ms") })
            #expect(problems.contains { $0.contains("base_url") })
            #expect(problems.contains { $0.contains("temperature") })
            #expect(problems.contains { $0.contains("different files") })
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func rejectsOutputFileNamesWithDirectories() {
        #expect(throws: ConfigError.self) { try ConfigLoader.parse("[output]\ntodos = \"../todos.md\"") }
    }

    @Test func loadingAMissingFileExplainsHowToCreateOne() {
        let missing = URL(fileURLWithPath: "/nonexistent/voxmd/config.toml")
        #expect(throws: ConfigError.notFound(path: missing.path)) { try ConfigLoader.load(from: missing) }
    }

    @Test func loadsFromDisk() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voxmd-\(UUID().uuidString).toml")
        defer { try? FileManager.default.removeItem(at: url) }
        try "[llm]\nmodel = \"phi\"".write(to: url, atomically: true, encoding: .utf8)
        #expect(try ConfigLoader.load(from: url).llm.model == "phi")
    }
}

@Suite struct ConfigPathTests {
    private let home = URL(fileURLWithPath: "/home/tester")

    @Test func macOSUsesApplicationSupport() {
        let url = ConfigPaths.configFile(platform: .macOS, home: home, environment: [:])
        #expect(url.path == "/home/tester/Library/Application Support/voxmd/config.toml")
    }

    @Test func linuxHonoursXDGConfigHome() {
        let url = ConfigPaths.configFile(platform: .linux, home: home, environment: ["XDG_CONFIG_HOME": "/etc/xdg-test"])
        #expect(url.path == "/etc/xdg-test/voxmd/config.toml")
    }

    @Test func linuxFallsBackToDotConfig() {
        #expect(ConfigPaths.configFile(platform: .linux, home: home, environment: [:]).path == "/home/tester/.config/voxmd/config.toml")
        // a relative XDG_CONFIG_HOME is invalid per the spec and ignored
        #expect(ConfigPaths.configFile(platform: .linux, home: home, environment: ["XDG_CONFIG_HOME": "relative"]).path == "/home/tester/.config/voxmd/config.toml")
    }

    @Test func expandsTilde() {
        #expect(ConfigPaths.expand("~", home: home).path == "/home/tester")
        #expect(ConfigPaths.expand("~/Documents/VoxMD", home: home).path == "/home/tester/Documents/VoxMD")
        #expect(ConfigPaths.expand("/abs/path", home: home).path == "/abs/path")
        // "~user" forms are not expanded; they stay literal paths
        #expect(ConfigPaths.expand("~other/x", home: home).path.hasSuffix("~other/x"))
    }
}
