import ArgumentParser
import Foundation
import VoxMDConfig
import VoxMDPlatform

/// Drives a running daemon from the outside: bind these to a shortcut of your desktop where the global hotkey
/// cannot be used (Wayland without access to `/dev/input`), or call them from scripts.
struct Record: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Start or stop a recording in the running daemon.",
        discussion: """
            Bind `voxmd record start` to the press and `voxmd record stop` to the release of a shortcut in your \
            window manager for hold-to-talk, or bind `voxmd record toggle` where only a single event is available. \
            The daemon (`voxmd run`) must be running.
            """,
        subcommands: [Start.self, Stop.self, Toggle.self, Status.self]
    )

    struct Start: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start recording.")
        @OptionGroup var options: ConfigOptions
        func run() throws { try Record.send(.start, options) }
    }

    struct Stop: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Stop recording and file the notes.")
        @OptionGroup var options: ConfigOptions
        func run() throws { try Record.send(.stop, options) }
    }

    struct Toggle: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Start recording, or stop it when one is running.")
        @OptionGroup var options: ConfigOptions
        func run() throws { try Record.send(.toggle, options) }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Say whether the daemon is recording.")
        @OptionGroup var options: ConfigOptions
        func run() throws { try Record.send(.status, options) }
    }

    fileprivate static func send(_ command: ControlCommand, _ options: ConfigOptions) throws {
        let path = controlSocketPath(try options.load())
        let reply: ControlReply
        do {
            reply = try ControlSocket.send(command, to: path)
        } catch {
            // Not a usage mistake, so no usage text: just say what is wrong.
            printError("voxmd: \(error)")
            throw ExitCode.failure
        }
        if reply.ok {
            print(reply.message)
        } else {
            printError("voxmd: \(reply.message)")
            throw ExitCode.failure
        }
    }
}
