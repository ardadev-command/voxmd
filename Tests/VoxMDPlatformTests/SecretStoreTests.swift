import Foundation
import Testing
@testable import VoxMDPlatform

@Suite struct SecretStoreTests {
    /// Plays the part of `secret-tool` and records how it was called.
    private final class FakeRunner: ProcessRunner, @unchecked Sendable {
        struct Call: Equatable { var executable: String; var arguments: [String]; var input: String? }
        private let lock = NSLock()
        private var calls: [Call] = []
        var results: [ProcessResult]

        init(_ results: [ProcessResult]) { self.results = results }

        var recorded: [Call] { lock.withLock { calls } }

        func run(_ executable: String, _ arguments: [String], input: Data?) throws -> ProcessResult {
            lock.withLock {
                calls.append(Call(executable: executable, arguments: arguments, input: input.map { String(decoding: $0, as: UTF8.self) }))
                return results.isEmpty ? ProcessResult(status: 0, output: Data(), errorOutput: "") : results.removeFirst()
            }
        }
    }

    private func result(_ status: Int32 = 0, output: String = "", error: String = "") -> ProcessResult {
        ProcessResult(status: status, output: Data(output.utf8), errorOutput: error)
    }

    private func store(_ runner: FakeRunner, tool: String? = "/usr/bin/secret-tool") -> SecretToolStore {
        SecretToolStore(service: "voxmd", executable: tool, runner: runner)
    }

    @Test func lookupReturnsTheStoredValueWithoutItsLineBreak() throws {
        let runner = FakeRunner([result(output: "sk-123\n")])
        #expect(try store(runner).secret(named: "llm") == "sk-123")
        #expect(runner.recorded == [.init(executable: "/usr/bin/secret-tool", arguments: ["lookup", "service", "voxmd", "name", "llm"], input: nil)])
    }

    @Test func aMissingSecretIsNilNotAnError() throws {
        #expect(try store(FakeRunner([result(1)])).secret(named: "llm") == nil)
    }

    @Test func aFailingKeyringIsAnError() {
        let runner = FakeRunner([result(1, error: "Cannot autolaunch D-Bus without X11 $DISPLAY")])
        #expect(throws: SecretError.failed("secret-tool failed (exit 1): Cannot autolaunch D-Bus without X11 $DISPLAY")) {
            try store(runner).secret(named: "llm")
        }
    }

    @Test func theValueTravelsThroughStdinNeverTheArguments() throws {
        let runner = FakeRunner([result()])
        try store(runner).save("sk-secret-value", named: "llm")

        let call = try #require(runner.recorded.first)
        #expect(call.input == "sk-secret-value")
        #expect(call.arguments == ["store", "--label=voxmd: llm", "service", "voxmd", "name", "llm"])
        #expect(!call.arguments.joined().contains("sk-secret-value"))
    }

    @Test func removeOnlyClearsWhatExists() throws {
        let runner = FakeRunner([result(1), result(output: "x"), result()])
        let store = store(runner)
        #expect(try store.remove(named: "llm") == false)
        #expect(try store.remove(named: "llm") == true)
        #expect(runner.recorded.last?.arguments == ["clear", "service", "voxmd", "name", "llm"])
    }

    @Test func withoutSecretToolItSaysHowToGetIt() {
        #expect(throws: SecretError.unavailable(SecretToolStore.missingTool)) {
            try store(FakeRunner([]), tool: nil).secret(named: "llm")
        }
    }

    @Test func namesAreCheckedBeforeAnythingRuns() {
        let runner = FakeRunner([])
        for name in ["", "has space", "semi;colon", "ünï", String(repeating: "a", count: 65)] {
            #expect(throws: SecretError.invalidName(name)) { try store(runner).secret(named: name) }
        }
        #expect(runner.recorded.isEmpty)
        #expect(SecretName.isValid("llm-key_2.prod"))
    }

    @Test func theEnvironmentWinsOverTheStore() {
        let stored = FixedStore(value: "from-store")
        let key = SecretResolver.resolve(
            environmentVariable: "KEY", secretName: "llm", environment: ["KEY": "from-env"], store: stored, warn: { _ in }
        )
        #expect(key == "from-env")
    }

    @Test func theStoreIsTheFallbackAndOnlyAskedWhenNamed() {
        let stored = FixedStore(value: "from-store")
        #expect(SecretResolver.resolve(environmentVariable: "KEY", secretName: "llm", environment: ["KEY": ""], store: stored, warn: { _ in }) == "from-store")
        #expect(SecretResolver.resolve(environmentVariable: "KEY", secretName: "", environment: [:], store: stored, warn: { _ in }) == nil)
        #expect(stored.lookups == 1)
    }

    @Test func aBrokenStoreWarnsAndLeavesTheKeyOut() {
        let broken = FixedStore(error: SecretError.failed("locked"))
        let warnings = Warnings()
        let key = SecretResolver.resolve(environmentVariable: "KEY", secretName: "llm", environment: [:], store: broken) { warnings.add($0) }
        #expect(key == nil)
        #expect(warnings.values == ["could not read the secret \"llm\": locked"])
    }

    #if os(macOS)
    /// Writes to the login keychain, so it only runs on request: `VOXMD_TEST_KEYCHAIN=1 swift test`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOXMD_TEST_KEYCHAIN"] == "1"))
    func keychainRoundTrip() throws {
        let store = KeychainSecretStore(service: "voxmd-test-\(UUID().uuidString)")
        defer { _ = try? store.remove(named: "probe") }

        #expect(try store.secret(named: "probe") == nil)
        try store.save("one", named: "probe")
        #expect(try store.secret(named: "probe") == "one")
        try store.save("two", named: "probe")
        #expect(try store.secret(named: "probe") == "two")
        #expect(try store.remove(named: "probe") == true)
        #expect(try store.secret(named: "probe") == nil)
        #expect(try store.remove(named: "probe") == false)
    }
    #endif
}

private final class FixedStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private let value: String?
    private let error: (any Error)?
    private var count = 0

    init(value: String? = nil, error: (any Error)? = nil) {
        self.value = value
        self.error = error
    }

    var lookups: Int { lock.withLock { count } }

    func secret(named name: String) throws -> String? {
        lock.withLock { count += 1 }
        if let error { throw error }
        return value
    }

    func save(_ value: String, named name: String) throws {}
    func remove(named name: String) throws -> Bool { false }
}

private final class Warnings: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ text: String) { lock.withLock { items.append(text) } }
    var values: [String] { lock.withLock { items } }
}
