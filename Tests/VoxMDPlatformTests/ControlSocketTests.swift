import Foundation
import Testing
@testable import VoxMDPlatform

/// A short directory under the temporary directory: a Unix socket path must fit in about 100 bytes, so the
/// usual `voxmd-tests-<uuid>` naming is too long.
private final class SocketDirectory: @unchecked Sendable {
    let path: String
    var socket: String { path + "/c.sock" }

    init() {
        path = FileManager.default.temporaryDirectory.path + "/vx-\(UUID().uuidString.prefix(8))"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        // The server narrows the process-wide umask while it binds, and tests run in parallel: a directory made
        // in that moment would lack its search bit, so set the mode explicitly.
        chmod(path, 0o700)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }
}

/// Counts what the server was asked, from the handler's concurrency domain.
private actor Calls {
    private(set) var commands: [ControlCommand] = []
    func add(_ command: ControlCommand) { commands.append(command) }
}

@Suite struct ControlSocketTests {
    @Test func answersEachCommandThroughTheHandler() async throws {
        let directory = SocketDirectory()
        let calls = Calls()
        let server = try ControlServer(path: directory.socket) { command in
            await calls.add(command)
            return ControlReply(ok: command != .stop, message: "did \(command.rawValue)")
        }
        server.start()
        defer { server.stop() }

        #expect(try ControlSocket.send(.start, to: directory.socket) == ControlReply(ok: true, message: "did start"))
        #expect(try ControlSocket.send(.stop, to: directory.socket) == ControlReply(ok: false, message: "did stop"))
        #expect(try ControlSocket.send(.toggle, to: directory.socket).ok)
        #expect(try ControlSocket.send(.status, to: directory.socket).message == "did status")
        #expect(await calls.commands == [.start, .stop, .toggle, .status])
    }

    @Test func theSocketIsPrivateToTheUser() throws {
        let directory = SocketDirectory()
        let server = try ControlServer(path: directory.socket) { _ in ControlReply(ok: true, message: "") }
        defer { server.stop() }

        var info = stat()
        #expect(lstat(directory.socket, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }

    @Test func rejectsWhatIsNotACommand() async throws {
        let directory = SocketDirectory()
        let calls = Calls()
        let server = try ControlServer(path: directory.socket) { command in
            await calls.add(command)
            return ControlReply(ok: true, message: "")
        }
        server.start()
        defer { server.stop() }

        let fd = try ControlSocket.makeSocket()
        defer { close(fd) }
        #expect(ControlSocket.connectSocket(fd, to: directory.socket) == 0)
        #expect(ControlSocket.writeAll(fd, Array("rm -rf /\n".utf8)))
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = read(fd, &buffer, buffer.count)
        let answer = ControlReply(wireText: String(decoding: buffer[0..<max(count, 0)], as: UTF8.self))

        #expect(!answer.ok)
        #expect(answer.message.contains("unknown command"))
        #expect(await calls.commands.isEmpty)
    }

    @Test func removesTheSocketFileWhenItStops() throws {
        let directory = SocketDirectory()
        let server = try ControlServer(path: directory.socket) { _ in ControlReply(ok: true, message: "") }
        server.start()
        #expect(FileManager.default.fileExists(atPath: directory.socket))
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: directory.socket))
        server.stop()  // a second stop is harmless
    }

    @Test func aSecondDaemonIsRefusedWhileTheFirstIsAlive() throws {
        let directory = SocketDirectory()
        let first = try ControlServer(path: directory.socket) { _ in ControlReply(ok: true, message: "first") }
        first.start()
        defer { first.stop() }

        #expect(throws: ControlError.alreadyRunning(directory.socket)) {
            try ControlServer(path: directory.socket) { _ in ControlReply(ok: true, message: "second") }
        }
        #expect(try ControlSocket.send(.status, to: directory.socket).message == "first")
    }

    @Test func replacesTheLeftoverOfADaemonThatDied() throws {
        let directory = SocketDirectory()
        // A socket file nobody listens on: bind and close without unlinking, as a crashed process leaves it.
        let fd = try ControlSocket.makeSocket()
        _ = try ControlSocket.withAddress(directory.socket) { bind(fd, $0, $1) }
        close(fd)
        #expect(FileManager.default.fileExists(atPath: directory.socket))

        let server = try ControlServer(path: directory.socket) { _ in ControlReply(ok: true, message: "fresh") }
        server.start()
        defer { server.stop() }
        #expect(try ControlSocket.send(.status, to: directory.socket).message == "fresh")
    }

    @Test func neverReplacesAFileThatIsNotASocket() throws {
        let directory = SocketDirectory()
        try "precious".write(toFile: directory.socket, atomically: true, encoding: .utf8)
        #expect(throws: ControlError.notASocket(directory.socket)) {
            try ControlServer(path: directory.socket) { _ in ControlReply(ok: true, message: "") }
        }
        #expect(try String(contentsOfFile: directory.socket, encoding: .utf8) == "precious")
    }

    @Test func tellsTheUserWhenNoDaemonIsRunning() {
        let directory = SocketDirectory()
        #expect(throws: ControlError.notRunning(directory.socket)) { try ControlSocket.send(.start, to: directory.socket) }
    }

    @Test func refusesAPathTooLongForAUnixSocket() {
        let path = "/tmp/" + String(repeating: "a", count: 200) + ".sock"
        #expect(throws: ControlError.pathTooLong(path)) {
            try ControlServer(path: path) { _ in ControlReply(ok: true, message: "") }
        }
    }

    @Test func choosesTheRuntimeDirectoryWhenThereIsOne() {
        #expect(ControlSocket.defaultPath(environment: ["XDG_RUNTIME_DIR": "/run/user/1000"], uid: 1000) == "/run/user/1000/voxmd.sock")
        #expect(ControlSocket.defaultPath(environment: ["XDG_RUNTIME_DIR": "/run/user/1000/"], uid: 1000) == "/run/user/1000/voxmd.sock")
    }

    @Test func fallsBackToAPerUserFileInTheTemporaryDirectory() {
        #expect(ControlSocket.defaultPath(environment: [:], uid: 501) == "/tmp/voxmd-501.sock")
        #expect(ControlSocket.defaultPath(environment: ["TMPDIR": "/var/folders/ab/T/"], uid: 501) == "/var/folders/ab/T/voxmd-501.sock")
        #expect(ControlSocket.defaultPath(environment: ["XDG_RUNTIME_DIR": "relative", "TMPDIR": "relative"], uid: 7) == "/tmp/voxmd-7.sock")
    }

    @Test func repliesSurviveTheWire() {
        #expect(ControlReply(wireText: ControlReply(ok: true, message: "recording").wireText) == ControlReply(ok: true, message: "recording"))
        #expect(ControlReply(wireText: ControlReply(ok: false, message: "a\nb").wireText) == ControlReply(ok: false, message: "a b"))
        #expect(!ControlReply(wireText: "").ok)
        #expect(!ControlReply(wireText: "garbage\n").ok)
    }
}
