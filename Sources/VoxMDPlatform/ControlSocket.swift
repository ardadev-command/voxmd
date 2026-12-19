import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// What `voxmd record` can ask the running daemon to do. It is how a compositor shortcut, a script or a
/// stream-deck button drives recording when the global hotkey is not an option (Wayland without `input` access).
public enum ControlCommand: String, Sendable, CaseIterable {
    case start, stop, toggle, status
}

public struct ControlReply: Sendable, Equatable {
    public var ok: Bool
    public var message: String

    public init(ok: Bool, message: String) {
        self.ok = ok
        self.message = message
    }

    var wireText: String { (ok ? "ok " : "error ") + message.replacingOccurrences(of: "\n", with: " ") + "\n" }

    init(wireText: String) {
        let line = wireText.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
        if line.hasPrefix("ok") {
            self.init(ok: true, message: String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        } else if line.hasPrefix("error") {
            self.init(ok: false, message: String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
        } else {
            self.init(ok: false, message: "unexpected answer from the daemon: \(line)")
        }
    }
}

public enum ControlError: Error, Equatable, CustomStringConvertible {
    case pathTooLong(String)
    case alreadyRunning(String)
    case notASocket(String)
    case notRunning(String)
    case system(String)

    public var description: String {
        switch self {
        case .pathTooLong(let path):
            "the control socket path is too long for a Unix socket: \(path)"
        case .alreadyRunning(let path):
            "another voxmd is already listening on \(path)"
        case .notASocket(let path):
            "\(path) exists and is not a socket, so voxmd will not replace it"
        case .notRunning(let path):
            "voxmd is not running (nothing is listening on \(path)). Start it with `voxmd run` or `voxmd service install`."
        case .system(let message):
            message
        }
    }
}

public enum ControlSocket {
    /// `$XDG_RUNTIME_DIR/voxmd.sock` where there is one (Linux login sessions: a per-user directory with mode
    /// 0700), else a per-user name in the temporary directory.
    public static func defaultPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: UInt32 = UInt32(getuid())
    ) -> String {
        if let runtime = environment["XDG_RUNTIME_DIR"], runtime.hasPrefix("/") {
            return runtime.hasSuffix("/") ? runtime + "voxmd.sock" : runtime + "/voxmd.sock"
        }
        var temporary = environment["TMPDIR"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/tmp"
        while temporary.count > 1, temporary.hasSuffix("/") { temporary.removeLast() }
        return (temporary == "/" ? "" : temporary) + "/voxmd-\(uid).sock"
    }

    // MARK: - Client

    /// Sends one command to the daemon and returns its answer.
    public static func send(_ command: ControlCommand, to path: String, timeout: TimeInterval = 30) throws -> ControlReply {
        let fd = try makeSocket()
        defer { close(fd) }
        setTimeout(fd, seconds: timeout)
        guard connectSocket(fd, to: path) == 0 else {
            let reason = errno
            if reason == ENOENT || reason == ECONNREFUSED { throw ControlError.notRunning(path) }
            throw ControlError.system("could not connect to \(path): \(String(cString: strerror(reason)))")
        }
        let request = Array((command.rawValue + "\n").utf8)
        guard writeAll(fd, request) else { throw ControlError.system("could not send the command: \(String(cString: strerror(errno)))") }

        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 512)
        while !answer.contains(UInt8(ascii: "\n")) {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw ControlError.system("no answer from the daemon: \(String(cString: strerror(errno)))")
            }
            if count == 0 { break }
            answer.append(contentsOf: buffer[0..<count])
        }
        return ControlReply(wireText: String(decoding: answer, as: UTF8.self))
    }

    /// Whether something accepts connections on `path`.
    static func isListening(at path: String) -> Bool {
        guard let fd = try? makeSocket() else { return false }
        defer { close(fd) }
        return connectSocket(fd, to: path) == 0
    }

    // MARK: - Plumbing shared with the server

    static func makeSocket() throws -> Int32 {
        #if canImport(Glibc)
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw ControlError.system("could not create a socket: \(String(cString: strerror(errno)))") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        #if os(macOS)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw ControlError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in path.utf8.enumerated() { raw[index] = byte }
        }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func connectSocket(_ fd: Int32, to path: String) -> Int32 {
        (try? withAddress(path) { connect(fd, $0, $1) }) ?? -1
    }

    static func setTimeout(_ fd: Int32, seconds: TimeInterval) {
        var value = timeval(tv_sec: Int(seconds), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count {
            #if canImport(Glibc)
            let written = Glibc.send(fd, Array(bytes[offset...]), bytes.count - offset, Int32(MSG_NOSIGNAL))
            #else
            let written = write(fd, Array(bytes[offset...]), bytes.count - offset)
            #endif
            if written < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += written
        }
        return true
    }
}

/// Listens on a Unix socket and answers each connection with one line. The socket is private to the user
/// (mode 0600), so anything that can connect is that user's own process.
public final class ControlServer: @unchecked Sendable {  // fd and thread handle are set once before `start`
    public typealias Handler = @Sendable (ControlCommand) async -> ControlReply

    public let path: String
    private let handler: Handler
    private let listener: Int32
    private let wake: WakePipe
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var started = false
    private var stopped = false

    /// Binds the socket. A leftover file of a daemon that died is replaced; a live daemon is an error.
    public init(path: String, handler: @escaping Handler) throws {
        self.path = path
        self.handler = handler

        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }

        var info = stat()
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw ControlError.notASocket(path) }
            if ControlSocket.isListening(at: path) { throw ControlError.alreadyRunning(path) }
            unlink(path)  // nobody answers: a stale file
        }

        let fd = try ControlSocket.makeSocket()
        let previousMask = umask(0o177)
        let bound = (try? ControlSocket.withAddress(path) { bind(fd, $0, $1) }) ?? -1
        let bindError = errno
        umask(previousMask)
        if bound != 0 {
            close(fd)
            if path.utf8.count >= MemoryLayout.size(ofValue: sockaddr_un().sun_path) { throw ControlError.pathTooLong(path) }
            throw ControlError.system("could not bind \(path): \(String(cString: strerror(bindError)))")
        }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0, let wake = WakePipe() else {
            close(fd)
            unlink(path)
            throw ControlError.system("could not listen on \(path): \(String(cString: strerror(errno)))")
        }
        self.listener = fd
        self.wake = wake
    }

    /// Starts answering connections on a thread of its own.
    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        let thread = Thread { [self] in
            serve()
            finished.signal()
        }
        thread.name = "voxmd.control"
        thread.start()
    }

    /// Stops listening and removes the socket file. Returns once the thread has ended.
    public func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        let wasStarted = started
        lock.unlock()

        wake.signal()
        if wasStarted { finished.wait() }
        close(listener)
        unlink(path)
    }

    private func serve() {
        while true {
            var fds = [pollfd(fd: wake.readEnd, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
            if poll(&fds, 2, -1) < 0 {
                if errno == EINTR { continue }
                return
            }
            if fds[0].revents != 0 { return }
            if fds[1].revents != 0 {
                let client = accept(listener, nil, nil)
                if client >= 0 {
                    answer(client)
                    close(client)
                }
            }
        }
    }

    /// One request, one answer. A slow or silent client is cut off by the receive timeout.
    private func answer(_ client: Int32) {
        ControlSocket.setTimeout(client, seconds: 2)
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 128)
        while !request.contains(UInt8(ascii: "\n")), request.count < 256 {
            let count = read(client, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { break }
            request.append(contentsOf: buffer[0..<count])
        }
        let word = String(decoding: request, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

        let reply: ControlReply
        if let command = ControlCommand(rawValue: word) {
            reply = runHandler(command)
        } else {
            let known = ControlCommand.allCases.map(\.rawValue).joined(separator: ", ")
            reply = ControlReply(ok: false, message: "unknown command \"\(word)\"; use one of: \(known)")
        }
        _ = ControlSocket.writeAll(client, Array(reply.wireText.utf8))
    }

    /// Runs the async handler to completion from this plain thread; the thread is not part of the cooperative
    /// pool, so waiting on it cannot starve the handler.
    private func runHandler(_ command: ControlCommand) -> ControlReply {
        let done = DispatchSemaphore(value: 0)
        let box = ReplyBox()
        let handler = self.handler
        Task {
            box.set(await handler(command))
            done.signal()
        }
        done.wait()
        return box.value
    }
}

private final class ReplyBox: @unchecked Sendable {  // written once before the semaphore is signalled
    private(set) var value = ControlReply(ok: false, message: "no answer")
    func set(_ reply: ControlReply) { value = reply }
}
