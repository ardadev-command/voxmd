import Foundation

/// A per-user launchd job that keeps `voxmd run` alive from login on.
public struct LaunchAgent: Sendable, Equatable {
    public static let defaultLabel = "com.voxmd.agent"

    public var label: String
    public var executable: String
    public var arguments: [String]
    public var logFile: String

    public init(
        label: String = LaunchAgent.defaultLabel,
        executable: String,
        arguments: [String] = ["run"],
        logFile: String
    ) {
        self.label = label
        self.executable = executable
        self.arguments = arguments
        self.logFile = logFile
    }

    public static func plistURL(label: String = defaultLabel, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    public static func defaultLogFile(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        home.appendingPathComponent("Library/Logs/voxmd.log").path
    }

    /// The property list launchd reads. It restarts the daemon after a crash, but not after a clean exit,
    /// so `voxmd` can be stopped on purpose. It carries no environment: API keys are never written to disk.
    public func plist() throws -> Data {
        let dictionary: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable] + arguments,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            "ThrottleInterval": 10,
            "StandardOutPath": logFile,
            "StandardErrorPath": logFile,
        ]
        return try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
    }
}

#if os(macOS)
/// Thin wrapper over `launchctl`; the user's GUI session domain is where login items live.
public enum LaunchControl {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    private static var domain: String { "gui/\(getuid())" }

    public static func load(plist: URL) throws {
        _ = try? run(["bootout", "\(domain)/\(plistLabel(plist))"])  // replace a running copy; fine if none
        try run(["bootstrap", domain, plist.path])
    }

    public static func unload(label: String) throws {
        try run(["bootout", "\(domain)/\(label)"])
    }

    public static func isLoaded(label: String) -> Bool {
        (try? run(["print", "\(domain)/\(label)"])) != nil
    }

    private static func plistLabel(_ plist: URL) -> String {
        plist.deletingPathExtension().lastPathComponent
    }

    @discardableResult
    private static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw Failure(description: "launchctl \(arguments.joined(separator: " ")) failed: \(text)")
        }
        return text
    }
}
#endif
