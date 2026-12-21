public enum DBusError: Error, Equatable, CustomStringConvertible {
    /// There is no bus to talk to.
    case noBus(String)
    case authenticationFailed(String)
    case disconnected
    case timedOut(String)
    case malformed(String)
    /// The other side answered a method call with an error.
    case remote(name: String, message: String)
    case system(String)

    public var description: String {
        switch self {
        case .noBus(let reason): "no D-Bus session bus: \(reason)"
        case .authenticationFailed(let reply): "the message bus refused the connection: \(reply)"
        case .disconnected: "the message bus closed the connection"
        case .timedOut(let what): "no answer to \(what) in time"
        case .malformed(let what): "malformed D-Bus data: \(what)"
        case .remote(let name, let message): message.isEmpty ? name : "\(message) (\(name))"
        case .system(let message): message
        }
    }
}
