import ArgumentParser
import Foundation
import VoxMDConfig
import VoxMDPlatform

struct Service: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start voxmd automatically at login (macOS LaunchAgent, Linux systemd user service).",
        subcommands: [Install.self, Uninstall.self, Status.self]
    )

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install and start the login service.",
            discussion: """
                The service runs this very binary, so reinstall after moving or rebuilding it. macOS asks for \
                Input Monitoring and Microphone permission for the program itself, not for Terminal. On Linux \
                your user needs to be in the `input` group for the hotkey, unless hotkey.backend is "portal".
                """
        )
        @OptionGroup var options: ConfigOptions

        func run() throws {
            #if os(macOS)
            let config = try options.load()
            _ = try parseHotkey(config)

            let executable = try Self.executablePath()
            var arguments = ["run"]
            if options.config != nil { arguments += ["--config", options.url.path] }

            let agent = LaunchAgent(executable: executable, arguments: arguments, logFile: LaunchAgent.defaultLogFile())
            let plistURL = LaunchAgent.plistURL(label: agent.label)
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: agent.logFile).deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try agent.plist().write(to: plistURL, options: .atomic)

            do {
                try LaunchControl.load(plist: plistURL)
            } catch {
                throw ValidationError("Wrote \(plistURL.path) but could not start it: \(error)")
            }
            print("Installed \(plistURL.path) and started it.")
            print("Log: \(agent.logFile)")
            print("Program: \(executable)")
            print("When macOS asks, allow Input Monitoring and Microphone for it; if it did not ask, add that program in")
            print("System Settings > Privacy & Security.")
            if ProcessInfo.processInfo.environment[config.llm.apiKeyEnv] != nil {
                print("Note: a launchd job does not see this shell's \(config.llm.apiKeyEnv). Run: launchctl setenv \(config.llm.apiKeyEnv) <your key>")
            }
            #elseif os(Linux)
            let config = try options.load()
            _ = try parseHotkey(config)

            var arguments = ["run"]
            if options.config != nil { arguments += ["--config", options.url.path] }
            let environmentFile = Self.environmentFile()
            let usesPortal = config.hotkey.backend == .portal
            let unit = SystemdUnit(
                executable: try currentExecutablePath(), arguments: arguments, environmentFile: environmentFile,
                needsGraphicalSession: usesPortal
            )

            guard SystemControl.isAvailable() else {
                throw ValidationError("systemd does not answer for this user (`systemctl --user` failed). Run voxmd under your own supervisor, or log in with a full session.")
            }
            let unitURL = SystemdUnit.unitURL()
            try FileManager.default.createDirectory(at: unitURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try unit.contents().write(to: unitURL, atomically: true, encoding: .utf8)
            if usesPortal { try PortalDesktopEntry.install(executable: unit.executable) }
            do {
                try SystemControl.enableAndRestart()
            } catch {
                throw ValidationError("Wrote \(unitURL.path) but could not start it: \(error)")
            }
            print("Installed \(unitURL.path) and started it.")
            print("Log: journalctl --user -u \(SystemdUnit.defaultName) -f")
            print("Program: \(unit.executable)")
            if ProcessInfo.processInfo.environment[config.llm.apiKeyEnv] != nil {
                print("Note: the service does not see this shell's \(config.llm.apiKeyEnv). Put \(config.llm.apiKeyEnv)=<your key> in \(environmentFile) (mode 600) and run: systemctl --user restart \(SystemdUnit.defaultName)")
            }
            #else
            throw ValidationError("Services are only supported on macOS and Linux.")
            #endif
        }

        #if os(Linux)
        /// Optional `KEY=value` file next to the config, read by the unit for secrets.
        private static func environmentFile() -> String {
            ConfigPaths.configFile().deletingLastPathComponent().appendingPathComponent("environment").path
        }

        #endif

        #if os(macOS)
        private static func executablePath() throws -> String {
            let path = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
            let resolved = path.path.hasPrefix("/")
                ? path
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(CommandLine.arguments[0]).standardizedFileURL
            guard FileManager.default.isExecutableFile(atPath: resolved.resolvingSymlinksInPath().path) else {
                throw ValidationError("Could not find this program's own path. Run it with its full path.")
            }
            return resolved.resolvingSymlinksInPath().path
        }
        #endif
    }

    struct Uninstall: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop the login service and remove it.")

        func run() throws {
            #if os(macOS)
            let label = LaunchAgent.defaultLabel
            let plistURL = LaunchAgent.plistURL(label: label)
            if LaunchControl.isLoaded(label: label) {
                try LaunchControl.unload(label: label)
            }
            if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
                print("Removed \(plistURL.path)")
            } else {
                print("Nothing to uninstall.")
            }
            #elseif os(Linux)
            let unitURL = SystemdUnit.unitURL()
            guard FileManager.default.fileExists(atPath: unitURL.path) else {
                print("Nothing to uninstall.")
                return
            }
            do {
                try SystemControl.disableNow()
            } catch {
                printError("warning: \(error)")  // not running or no user manager: still remove the file
            }
            try FileManager.default.removeItem(at: unitURL)
            print("Removed \(unitURL.path)")
            let desktopEntry = PortalDesktopEntry.url()
            if FileManager.default.fileExists(atPath: desktopEntry.path) {
                try FileManager.default.removeItem(at: desktopEntry)
                print("Removed \(desktopEntry.path)")
            }
            #else
            throw ValidationError("Services are only supported on macOS and Linux.")
            #endif
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show whether the login service is installed and running.")

        func run() throws {
            #if os(macOS)
            let label = LaunchAgent.defaultLabel
            let installed = FileManager.default.fileExists(atPath: LaunchAgent.plistURL(label: label).path)
            let running = LaunchControl.isLoaded(label: label)
            print("Installed: \(installed ? "yes" : "no")")
            print("Loaded in launchd: \(running ? "yes" : "no")")
            print("Log: \(LaunchAgent.defaultLogFile())")
            if installed != running { throw ExitCode.failure }
            #elseif os(Linux)
            let unitURL = SystemdUnit.unitURL()
            let installed = FileManager.default.fileExists(atPath: unitURL.path)
            let enabled = SystemControl.isEnabled()
            let active = SystemControl.isActive()
            print("Installed: \(installed ? "yes" : "no") (\(unitURL.path))")
            print("Enabled at login: \(enabled ? "yes" : "no")")
            print("Running: \(active ? "yes" : "no")")
            print("Log: journalctl --user -u \(SystemdUnit.defaultName)")
            if installed != active { throw ExitCode.failure }
            #else
            throw ValidationError("Services are only supported on macOS and Linux.")
            #endif
        }
    }
}
