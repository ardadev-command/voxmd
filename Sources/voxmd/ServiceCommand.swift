import ArgumentParser
import Foundation
import VoxMDConfig
import VoxMDPlatform

struct Service: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start voxmd automatically at login (macOS LaunchAgent).",
        subcommands: [Install.self, Uninstall.self, Status.self]
    )

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install and start the LaunchAgent.",
            discussion: """
                The agent runs this very binary, so reinstall after moving or rebuilding it. macOS asks for \
                Input Monitoring and Microphone permission for the program itself, not for Terminal.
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
            #else
            throw ValidationError("Services are only supported on macOS so far.")
            #endif
        }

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
        static let configuration = CommandConfiguration(abstract: "Stop the LaunchAgent and remove it.")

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
            #else
            throw ValidationError("Services are only supported on macOS so far.")
            #endif
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show whether the LaunchAgent is installed and running.")

        func run() throws {
            #if os(macOS)
            let label = LaunchAgent.defaultLabel
            let installed = FileManager.default.fileExists(atPath: LaunchAgent.plistURL(label: label).path)
            let running = LaunchControl.isLoaded(label: label)
            print("Installed: \(installed ? "yes" : "no")")
            print("Loaded in launchd: \(running ? "yes" : "no")")
            print("Log: \(LaunchAgent.defaultLogFile())")
            if installed != running { throw ExitCode.failure }
            #else
            throw ValidationError("Services are only supported on macOS so far.")
            #endif
        }
    }
}
