import Foundation

/// What running a program produced.
struct ProcessResult: Sendable {
    var status: Int32
    var output: Data
    var errorOutput: String
}

/// Runs a program and waits for it. A protocol so that tests can fake `secret-tool`.
protocol ProcessRunner: Sendable {
    func run(_ executable: String, _ arguments: [String], input: Data?) throws -> ProcessResult
}

struct SystemProcessRunner: ProcessRunner {
    func run(_ executable: String, _ arguments: [String], input: Data?) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let stdin = Pipe()
        process.standardInput = stdin
        try process.run()
        // The secret goes through the pipe, never through the argument list, which other users can read with `ps`.
        if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
        try? stdin.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ProcessResult(
            status: process.terminationStatus, output: data, errorOutput: String(decoding: errorData, as: UTF8.self)
        )
    }
}

/// Secrets in the freedesktop Secret Service (GNOME Keyring, KWallet, KeePassXC), through libsecret's
/// `secret-tool`. Each secret has the attributes `service = voxmd` and `name = <name>`.
public struct SecretToolStore: SecretStore {
    private let service: String
    private let executable: String?
    private let runner: any ProcessRunner

    public init(service: String = "voxmd") {
        self.init(service: service, executable: Launch.find("secret-tool"), runner: SystemProcessRunner())
    }

    init(service: String, executable: String?, runner: any ProcessRunner) {
        self.service = service
        self.executable = executable
        self.runner = runner
    }

    static let missingTool = "secret-tool is not installed (package libsecret-tools or libsecret), so secrets cannot be stored."

    static func lookupArguments(service: String, name: String) -> [String] {
        ["lookup", "service", service, "name", name]
    }

    static func storeArguments(service: String, name: String) -> [String] {
        ["store", "--label=\(service): \(name)", "service", service, "name", name]
    }

    static func clearArguments(service: String, name: String) -> [String] {
        ["clear", "service", service, "name", name]
    }

    public func secret(named name: String) throws -> String? {
        try SecretName.validate(name)
        let result = try run(Self.lookupArguments(service: service, name: name), input: nil)
        // `secret-tool lookup` exits 1 with no output when nothing matches. Anything on stderr is a real problem
        // (no keyring daemon, locked collection).
        if result.status != 0 {
            if result.output.isEmpty, result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            throw SecretError.failed(Self.explain(result))
        }
        let value = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .newlines)
        return value.isEmpty ? nil : value
    }

    public func save(_ value: String, named name: String) throws {
        try SecretName.validate(name)
        let result = try run(Self.storeArguments(service: service, name: name), input: Data(value.utf8))
        guard result.status == 0 else { throw SecretError.failed(Self.explain(result)) }
    }

    @discardableResult
    public func remove(named name: String) throws -> Bool {
        try SecretName.validate(name)
        let existed = try secret(named: name) != nil
        guard existed else { return false }
        let result = try run(Self.clearArguments(service: service, name: name), input: nil)
        guard result.status == 0 else { throw SecretError.failed(Self.explain(result)) }
        return true
    }

    private func run(_ arguments: [String], input: Data?) throws -> ProcessResult {
        guard let executable else { throw SecretError.unavailable(Self.missingTool) }
        do {
            return try runner.run(executable, arguments, input: input)
        } catch {
            throw SecretError.failed("could not run secret-tool: \(error)")
        }
    }

    private static func explain(_ result: ProcessResult) -> String {
        let message = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return "secret-tool failed (exit \(result.status))" + (message.isEmpty ? "" : ": \(message)")
    }
}
