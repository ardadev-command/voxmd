import Foundation

/// Fire-and-forget helper for the feedback programs: it must never delay or fail a recording.
enum Launch {
    /// Starts `path` with `arguments` when it exists and is executable; does not wait for it.
    static func detached(_ path: String, _ arguments: [String]) {
        guard FileManager.default.isExecutableFile(atPath: path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Reap the child so a long-running daemon does not collect zombies.
        process.terminationHandler = { _ in }
        try? process.run()
    }

    /// The first executable called `name` in `PATH`.
    static func find(_ name: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
        for directory in (path ?? "/usr/local/bin:/usr/bin:/bin").split(separator: ":") {
            let candidate = "\(directory)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}
