import Foundation
#if canImport(Glibc)
import Glibc
#endif
import VoxMDDBus

/// A message bus for one client, on a Unix socket in the temporary directory. It does the authentication and
/// leaves every method call to the test.
package final class FakeBus: @unchecked Sendable {  // state is guarded by `lock`
    package typealias Handler = @Sendable (DBusMessage, FakeBus) -> Void

    package let address: DBusAddress
    private let path: String
    private let handler: Handler
    private let listener: Int32
    private let lock = NSLock()
    private var client: Int32 = -1
    private var lastSerial: UInt32 = 0
    private var calls: [DBusMessage] = []

    package init(handler: @escaping Handler) throws {
        // Socket paths are short (104 bytes on macOS), so neither is the name.
        path = NSTemporaryDirectory() + "vx-bus-" + String(UUID().uuidString.prefix(8))
        address = .path(path)
        self.handler = handler
        #if canImport(Glibc)
        listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        var raw = sockaddr_un()
        raw.sun_family = sa_family_t(AF_UNIX)
        let name = Array(path.utf8)
        withUnsafeMutableBytes(of: &raw.sun_path) { $0.copyBytes(from: name) }
        let bound = withUnsafePointer(to: &raw) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(listener, 1) == 0 else { throw DBusError.system("the fake bus could not listen") }

        let thread = Thread { [self] in serve() }
        thread.start()
    }

    /// Every method call received so far, in order.
    package var received: [DBusMessage] {
        lock.withLock { calls }
    }

    /// Sends a message to the client, as `sender`.
    package func send(_ message: DBusMessage, from sender: String) {
        var outgoing = message
        outgoing.sender = sender
        lock.withLock {
            lastSerial += 1
            outgoing.serial = lastSerial
            guard client >= 0, let bytes = try? outgoing.encoded() else { return }
            write(bytes)
        }
    }

    package func reply(to call: DBusMessage, _ body: [DBusValue] = [], from sender: String = "org.freedesktop.DBus") {
        var message = DBusMessage(kind: .methodReturn, body: body)
        message.replySerial = call.serial
        send(message, from: sender)
    }

    package func fail(_ call: DBusMessage, _ name: String, _ text: String = "", from sender: String = "org.freedesktop.DBus") {
        var message = DBusMessage(kind: .error, body: [.string(text)])
        message.errorName = name
        message.replySerial = call.serial
        send(message, from: sender)
    }

    /// Hangs up on the client.
    package func disconnect() {
        lock.withLock {
            if client >= 0 { shutdown(client, Int32(SHUT_RDWR)) }
        }
    }

    deinit {
        close(listener)
        unlink(path)
    }

    private func write(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            #if canImport(Glibc)
            let written = Glibc.send(client, Array(bytes[offset...]), bytes.count - offset, Int32(MSG_NOSIGNAL))
            #else
            let written = Darwin.send(client, Array(bytes[offset...]), bytes.count - offset, 0)
            #endif
            guard written > 0 else { return }
            offset += written
        }
    }

    private func serve() {
        let accepted = accept(listener, nil, nil)
        guard accepted >= 0 else { return }
        #if os(macOS)
        var on: Int32 = 1
        setsockopt(accepted, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        lock.withLock { client = accepted }
        defer {
            lock.withLock { client = -1 }
            close(accepted)
        }

        var incoming: [UInt8] = []
        func fill() -> Bool {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(accepted, &buffer, buffer.count)
            guard count > 0 else { return false }
            incoming.append(contentsOf: buffer[0..<count])
            return true
        }
        func line() -> String? {
            while true {
                if let end = incoming.firstIndex(of: 10) {
                    let text = String(decoding: incoming[..<end], as: UTF8.self)
                    incoming.removeSubrange(...end)
                    return text.trimmingCharacters(in: CharacterSet(charactersIn: "\r\0"))
                }
                if !fill() { return nil }
            }
        }

        guard let auth = line(), auth.hasPrefix("AUTH EXTERNAL ") else { return }
        lock.withLock { write(Array("OK 0123456789abcdef\r\n".utf8)) }
        guard line() == "BEGIN" else { return }

        while true {
            while let length = try? DBusMessage.encodedLength(of: incoming), incoming.count >= length {
                let bytes = Array(incoming[0..<length])
                incoming.removeFirst(length)
                guard let message = try? DBusMessage.decode(bytes), message.kind == .methodCall else { continue }
                lock.withLock { calls.append(message) }
                handler(message, self)
            }
            if !fill() { return }
        }
    }
}
