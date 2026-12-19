import ArgumentParser
import Foundation
import Logging
import VoxMDConfig

@main
struct VoxMD: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "voxmd",
        abstract: "Hold a key, talk, and get tidy Markdown notes.",
        version: "0.1.0",
        subcommands: [Run.self, Record.self, Doctor.self, Service.self, Transcribe.self, Retry.self, AdoptNotes.self, Secret.self, ConfigCommand.self]
    )

    /// Synchronous on purpose: the main thread has to belong to whoever runs the event loop. Swift's async `main`
    /// would park it in a plain run loop, and AppKit cannot serve a menu-bar icon from there (see `ApplicationHost`).
    /// The command itself runs in a task; the main thread only hosts the loop and never returns.
    static func main() {
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = .error  // commands report failures themselves
            return handler
        }
        let parsed: any ParsableCommand
        do {
            parsed = try parseAsRoot()
        } catch {
            exit(withError: error)
        }
        let job = CommandJob(parsed)
        Task {
            do {
                try await job.run()
                Foundation.exit(0)
            } catch {
                exit(withError: error)
            }
        }
        let showsMenuBar = parsed is Run
        MainActor.assumeIsolated { ApplicationHost.run(showsMenuBar: showsMenuBar) }
        dispatchMain()
    }
}

/// A parsed command, moved into the task that runs it. `@unchecked Sendable`: the command is only touched by that task.
private final class CommandJob: @unchecked Sendable {
    private var command: any ParsableCommand

    init(_ command: any ParsableCommand) {
        self.command = command
    }

    func run() async throws {
        if var asynchronous = command as? any AsyncParsableCommand {
            try await asynchronous.run()
            command = asynchronous
        } else {
            try command.run()
        }
    }
}

struct ConfigOptions: ParsableArguments {
    @Option(name: .shortAndLong, help: "Use this config file instead of the default location.")
    var config: String?

    var url: URL {
        config.map { ConfigPaths.expand($0) } ?? ConfigPaths.configFile()
    }
}

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Create and inspect the configuration file.",
        subcommands: [Path.self, Initialize.self, Check.self]
    )

    struct Path: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "path", abstract: "Print where the configuration file is expected."
        )
        @OptionGroup var options: ConfigOptions

        func run() {
            print(options.url.path)
        }
    }

    struct Initialize: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "init", abstract: "Write a commented example configuration file."
        )
        @OptionGroup var options: ConfigOptions
        @Flag(help: "Overwrite an existing file.") var force = false

        func run() throws {
            let url = options.url
            if FileManager.default.fileExists(atPath: url.path), !force {
                throw ValidationError("\(url.path) already exists. Use --force to overwrite it.")
            }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try ConfigLoader.exampleTOML().write(to: url, atomically: true, encoding: .utf8)
            print("Wrote \(url.path)")
        }
    }

    struct Check: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "check", abstract: "Validate the configuration file."
        )
        @OptionGroup var options: ConfigOptions

        func run() throws {
            do {
                let config = try ConfigLoader.load(from: options.url)
                print("Config OK: \(options.url.path)")
                print("  output: \(ConfigPaths.expand(config.output.root).path)")
                print("  llm:    \(config.llm.model) @ \(config.llm.baseURL)")
            } catch let error as ConfigError {
                throw ValidationError(error.description)
            }
        }
    }
}
