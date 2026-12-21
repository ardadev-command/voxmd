import Foundation

/// Where a message bus listens. Only Unix sockets: that is what a session bus uses.
public enum DBusAddress: Sendable, Equatable {
    case path(String)
    /// A name in Linux's abstract socket namespace.
    case abstract(String)

    /// Parses a server address such as `unix:path=/run/user/1000/bus;unix:abstract=/tmp/x,guid=…`, keeping the
    /// entries voxmd can connect to.
    public static func parse(_ text: String) -> [DBusAddress] {
        text.split(separator: ";").compactMap { entry in
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0] == "unix" else { return nil }
            for option in parts[1].split(separator: ",") {
                let pair = option.split(separator: "=", maxSplits: 1)
                guard pair.count == 2, let value = unescape(pair[1]), !value.isEmpty else { continue }
                if pair[0] == "path" { return .path(value) }
                if pair[0] == "abstract" { return .abstract(value) }
            }
            return nil
        }
    }

    /// Values escape bytes as `%` and two hexadecimal digits.
    private static func unescape(_ text: Substring) -> String? {
        var bytes: [UInt8] = []
        var rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "%") else {
                bytes.append(byte)
                continue
            }
            guard rest.count >= 2, let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) else {
                return nil
            }
            bytes.append(value)
            rest = rest.dropFirst(2)
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    /// The session bus of this login: `DBUS_SESSION_BUS_ADDRESS`, else the socket systemd puts in the runtime
    /// directory.
    public static func session(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [DBusAddress] {
        if let text = environment["DBUS_SESSION_BUS_ADDRESS"], !text.isEmpty { return parse(text) }
        if let runtime = environment["XDG_RUNTIME_DIR"], runtime.hasPrefix("/") { return [.path(runtime + "/bus")] }
        return []
    }
}
