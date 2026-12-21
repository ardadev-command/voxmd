import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// One authenticated connection to a message bus. It is not thread safe: whoever holds it uses it from one
/// thread at a time.
///
/// It blocks only in `call` and `receive`. A caller that waits for other things too can `poll` `descriptor`,
/// then `readAvailable()` and drain `nextMessage()`.
public final class DBusConnection {
    public static let busName = "org.freedesktop.DBus"
    private static let busPath = "/org/freedesktop/DBus"

    public let descriptor: Int32
    /// The name the bus gave this connection, such as `:1.42`.
    public private(set) var uniqueName = ""

    private var incoming: [UInt8] = []
    /// Messages that arrived while `call` was waiting for its answer, oldest first.
    private var queued: [DBusMessage] = []
    private var lastSerial: UInt32 = 0

    /// Connects to the first address that accepts, authenticates and says hello.
    public init(addresses: [DBusAddress], timeout: Duration = .seconds(10)) throws {
        guard !addresses.isEmpty else {
            throw DBusError.noBus("neither DBUS_SESSION_BUS_ADDRESS nor XDG_RUNTIME_DIR says where it is")
        }
        var failure = ""
        var connected: Int32?
        for address in addresses {
            do {
                connected = try Self.connect(to: address)
                break
            } catch {
                failure = "\(error)"
            }
        }
        guard let connected else { throw DBusError.noBus(failure) }
        descriptor = connected

        try authenticate(deadline: .now + timeout)
        let reply = try call(Self.busCall("Hello"), timeout: timeout)
        guard let name = reply.first?.text else { throw DBusError.malformed("Hello returned no name") }
        uniqueName = name
    }

    deinit {
        close(descriptor)
    }

    // MARK: - Messages

    /// Sends a message and returns the serial number an answer will refer to.
    @discardableResult
    public func send(_ message: DBusMessage) throws -> UInt32 {
        lastSerial &+= 1
        if lastSerial == 0 { lastSerial = 1 }
        var numbered = message
        numbered.serial = lastSerial
        try write(numbered.encoded())
        return lastSerial
    }

    /// Calls a method and returns what it answered. Anything else that arrives meanwhile is kept for
    /// `nextMessage()`.
    public func call(_ message: DBusMessage, timeout: Duration = .seconds(10)) throws -> [DBusValue] {
        let serial = try send(message)
        let deadline = ContinuousClock.now + timeout
        while true {
            while let next = try parseNext() {
                guard next.replySerial == serial, next.kind == .methodReturn || next.kind == .error else {
                    queued.append(next)
                    continue
                }
                if next.kind == .error {
                    throw DBusError.remote(name: next.errorName ?? "", message: next.body.first?.text ?? "")
                }
                return next.body
            }
            guard try waitUntilReadable(until: deadline) else {
                throw DBusError.timedOut(message.member ?? "a method call")
            }
            try readAvailable()
        }
    }

    /// The next message that is already here. Never blocks.
    public func nextMessage() throws -> DBusMessage? {
        if !queued.isEmpty { return queued.removeFirst() }
        return try parseNext()
    }

    /// The next message, waiting for one if need be. Nil when none came in time.
    public func receive(timeout: Duration) throws -> DBusMessage? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let message = try nextMessage() { return message }
            guard try waitUntilReadable(until: deadline) else { return nil }
            try readAvailable()
        }
    }

    /// Takes in what the socket holds without blocking.
    public func readAvailable() throws {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var total = 0
        while true {
            let count = recv(descriptor, &buffer, buffer.count, Int32(MSG_DONTWAIT))
            if count > 0 {
                incoming.append(contentsOf: buffer[0..<count])
                total += count
                // Leave the rest for the next round rather than let a chatty peer keep us here.
                if total >= 1 << 20 { return }
                continue
            }
            if count == 0 {
                // What came before the end is still worth parsing; the next call reports the end.
                if total > 0 { return }
                throw DBusError.disconnected
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            if total > 0 { return }
            throw DBusError.disconnected
        }
    }

    // MARK: - The bus itself

    static func busCall(_ member: String, _ body: [DBusValue] = []) -> DBusMessage {
        .methodCall(destination: busName, path: busPath, interface: busName, member: member, body: body)
    }

    /// Asks the bus to deliver the signals that match `rule`.
    public func addMatch(_ rule: String) throws {
        _ = try call(Self.busCall("AddMatch", [.string(rule)]))
    }

    /// The unique name that owns a well-known name, or nil when nobody does.
    public func owner(of name: String) throws -> String? {
        do {
            return try call(Self.busCall("GetNameOwner", [.string(name)])).first?.text
        } catch DBusError.remote("org.freedesktop.DBus.Error.NameHasNoOwner", _) {
            return nil
        }
    }

    /// Starts the service behind a well-known name, for names that are started on demand.
    public func startService(_ name: String, timeout: Duration = .seconds(25)) throws {
        _ = try call(Self.busCall("StartServiceByName", [.string(name), .uint32(0)]), timeout: timeout)
    }

    // MARK: - Socket

    private func parseNext() throws -> DBusMessage? {
        while let length = try DBusMessage.encodedLength(of: incoming), incoming.count >= length {
            let bytes = Array(incoming[0..<length])
            incoming.removeFirst(length)
            if let message = try DBusMessage.decode(bytes) { return message }
        }
        return nil
    }

    private func waitUntilReadable(until deadline: ContinuousClock.Instant) throws -> Bool {
        while true {
            let left = ContinuousClock.now.duration(to: deadline).components
            let milliseconds = left.seconds * 1000 + left.attoseconds / 1_000_000_000_000_000
            guard milliseconds > 0 else { return false }
            var watched = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&watched, 1, Int32(clamping: milliseconds))
            if ready > 0 { return true }
            if ready == 0 { return false }
            if errno != EINTR { throw DBusError.system("poll failed: \(String(cString: strerror(errno)))") }
        }
    }

    private func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            #if canImport(Glibc)
            let written = Glibc.send(descriptor, Array(bytes[offset...]), bytes.count - offset, Int32(MSG_NOSIGNAL))
            #else
            let written = Darwin.send(descriptor, Array(bytes[offset...]), bytes.count - offset, 0)
            #endif
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { throw DBusError.disconnected }
            offset += written
        }
    }

    /// The `EXTERNAL` mechanism: the bus reads our user id from the socket, and we say which one we claim.
    private func authenticate(deadline: ContinuousClock.Instant) throws {
        let claimed = String(getuid()).utf8.map { String(format: "%02x", $0) }.joined()
        try write([0] + Array("AUTH EXTERNAL \(claimed)\r\n".utf8))

        let end: [UInt8] = [13, 10]
        while !incoming.contains(10) {
            guard incoming.count < 4096, try waitUntilReadable(until: deadline) else {
                throw DBusError.timedOut("the authentication")
            }
            try readAvailable()
        }
        let reply = incoming.prefix { !end.contains($0) }
        let text = String(decoding: reply, as: UTF8.self)
        guard text.hasPrefix("OK ") else { throw DBusError.authenticationFailed(text) }
        incoming.removeAll()
        try write(Array("BEGIN\r\n".utf8))
    }

    private static func connect(to address: DBusAddress) throws -> Int32 {
        var raw = sockaddr_un()
        raw.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: raw.sun_path)
        let name: [UInt8]
        var length = MemoryLayout<sockaddr_un>.size
        switch address {
        case .path(let path):
            name = Array(path.utf8)
            guard name.count < capacity else { throw DBusError.noBus("the socket path is too long: \(path)") }
        case .abstract(let abstract):
            #if os(Linux)
            // A leading NUL, and the address length says where the name ends.
            name = [0] + Array(abstract.utf8)
            guard name.count <= capacity else { throw DBusError.noBus("the socket name is too long: \(abstract)") }
            length = MemoryLayout<sockaddr_un>.size - capacity + name.count
            #else
            throw DBusError.noBus("abstract sockets exist only on Linux")
            #endif
        }
        withUnsafeMutableBytes(of: &raw.sun_path) { destination in
            destination.initializeMemory(as: UInt8.self, repeating: 0)
            destination.copyBytes(from: name)
        }

        #if canImport(Glibc)
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw DBusError.system("could not create a socket: \(String(cString: strerror(errno)))") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        #if os(macOS)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        // A bus that stops reading must not hang us for ever.
        var sendTimeout = timeval()
        sendTimeout.tv_sec = 10
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))

        let result = withUnsafePointer(to: &raw) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #if canImport(Glibc)
                Glibc.connect(fd, $0, socklen_t(length))
                #else
                Darwin.connect(fd, $0, socklen_t(length))
                #endif
            }
        }
        guard result == 0 else {
            let reason = String(cString: strerror(errno))
            close(fd)
            throw DBusError.noBus("could not connect to it: \(reason)")
        }
        return fd
    }
}
