import Foundation

/// A `systemd --user` service that keeps `voxmd run` alive from login on: the Linux counterpart of `LaunchAgent`.
public struct SystemdUnit: Sendable, Equatable {
    public static let defaultName = "voxmd.service"

    public var executable: String
    public var arguments: [String]
    /// Optional `KEY=value` file for secrets such as the LLM API key; read by systemd, never written by voxmd.
    public var environmentFile: String?
    /// Start with the desktop session instead of at login: the desktop portal is only there from then on.
    public var needsGraphicalSession: Bool

    public init(
        executable: String, arguments: [String] = ["run"], environmentFile: String? = nil,
        needsGraphicalSession: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environmentFile = environmentFile
        self.needsGraphicalSession = needsGraphicalSession
    }

    /// `$XDG_CONFIG_HOME/systemd/user/voxmd.service`, the place `systemctl --user` looks first.
    public static func unitURL(
        name: String = defaultName,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let base: URL
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            base = URL(fileURLWithPath: xdg)
        } else {
            base = home.appendingPathComponent(".config")
        }
        return base.appendingPathComponent("systemd/user/\(name)")
    }

    /// Quotes one word of an `ExecStart=` line. systemd expands `%` specifiers and `$` variables even inside
    /// quotes, so both are doubled to stay literal.
    static func quote(_ word: String) -> String {
        var escaped = ""
        for character in word {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "%": escaped += "%%"
            case "$": escaped += "$$"
            case "\n": escaped += "\\n"
            default: escaped.append(character)
            }
        }
        return "\"" + escaped + "\""
    }

    /// The unit file. It restarts the daemon after a crash but not after a clean exit (`SIGTERM` makes `voxmd run`
    /// finish the recording in progress and exit 0), so `systemctl --user stop voxmd` stays stopped.
    public func contents() -> String {
        let command = ([executable] + arguments).map(Self.quote).joined(separator: " ")
        var service = [
            "Type=simple",
            "ExecStart=\(command)",
            "Restart=on-failure",
            "RestartSec=10",
            // Time to finish a recording and the queue before systemd gives up and kills the daemon.
            "TimeoutStopSec=120",
        ]
        if let environmentFile {
            // The leading "-" makes the file optional.
            service.append("EnvironmentFile=-\(environmentFile.replacingOccurrences(of: "%", with: "%%"))")
        }
        var unit = ["Description=VoxMD hold-to-talk voice notes"]
        var target = "default.target"
        if needsGraphicalSession {
            target = "graphical-session.target"
            unit += ["After=\(target)", "PartOf=\(target)"]
        }
        return """
        [Unit]
        \(unit.joined(separator: "\n"))

        [Service]
        \(service.joined(separator: "\n"))

        [Install]
        WantedBy=\(target)

        """
    }
}

/// Thin wrapper over `systemctl --user`.
public enum SystemControl {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public static func enableAndRestart(unit: String = SystemdUnit.defaultName) throws {
        try run(["daemon-reload"])
        // `reenable` also moves the link when the unit changed the target it belongs to.
        try run(["reenable", unit])
        // `restart` also starts a stopped unit, and it picks up a rebuilt binary of one that is already running.
        try run(["restart", unit])
    }

    public static func disableNow(unit: String = SystemdUnit.defaultName) throws {
        try run(["disable", "--now", unit])
        try run(["daemon-reload"])
    }

    public static func isActive(unit: String = SystemdUnit.defaultName) -> Bool {
        (try? run(["is-active", "--quiet", unit])) != nil
    }

    public static func isEnabled(unit: String = SystemdUnit.defaultName) -> Bool {
        (try? run(["is-enabled", "--quiet", unit])) != nil
    }

    /// Whether a user manager answers at all (false in a container or over a plain `su`).
    public static func isAvailable() -> Bool {
        (try? run(["show", "--property=Version"])) != nil
    }

    @discardableResult
    private static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["systemctl", "--user"] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            throw Failure(description: "could not run systemctl: \(error)")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw Failure(description: "systemctl --user \(arguments.joined(separator: " ")) failed: \(text)")
        }
        return text
    }
}
