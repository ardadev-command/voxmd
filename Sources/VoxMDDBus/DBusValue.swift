/// A D-Bus value, carrying enough type information to be put on the wire.
public indirect enum DBusValue: Sendable, Equatable {
    case byte(UInt8)
    case boolean(Bool)
    case int16(Int16)
    case uint16(UInt16)
    case int32(Int32)
    case uint32(UInt32)
    case int64(Int64)
    case uint64(UInt64)
    case double(Double)
    case string(String)
    case objectPath(String)
    case signature(String)
    /// An index into the file descriptors passed with a message. voxmd never asks for any.
    case unixFD(UInt32)
    /// An array. `element` is the signature of every element, which an empty array still has to say.
    case array(element: String, [DBusValue])
    case structure([DBusValue])
    case dictEntry(key: DBusValue, value: DBusValue)
    case variant(DBusValue)

    public var signature: String {
        switch self {
        case .byte: "y"
        case .boolean: "b"
        case .int16: "n"
        case .uint16: "q"
        case .int32: "i"
        case .uint32: "u"
        case .int64: "x"
        case .uint64: "t"
        case .double: "d"
        case .string: "s"
        case .objectPath: "o"
        case .signature: "g"
        case .unixFD: "h"
        case .array(let element, _): "a" + element
        case .structure(let fields): "(" + fields.map(\.signature).joined() + ")"
        case .dictEntry(let key, let value): "{" + key.signature + value.signature + "}"
        case .variant: "v"
        }
    }

    /// An `a{sv}` dictionary, the way D-Bus passes named options.
    public static func vardict(_ entries: [(String, DBusValue)]) -> DBusValue {
        .array(element: "{sv}", entries.map { .dictEntry(key: .string($0.0), value: .variant($0.1)) })
    }

    /// The text of a string, an object path or a signature.
    public var text: String? {
        switch self {
        case .string(let text), .objectPath(let text), .signature(let text): text
        default: nil
        }
    }

    /// The elements of an array or the fields of a structure.
    public var elements: [DBusValue]? {
        switch self {
        case .array(_, let elements): elements
        case .structure(let fields): fields
        default: nil
        }
    }

    /// The entries of an `a{sv}`, with the variants unwrapped.
    public var dictionary: [String: DBusValue]? {
        guard case .array("{sv}", let entries) = self else { return nil }
        var result: [String: DBusValue] = [:]
        for case .dictEntry(let key, let value) in entries {
            guard let name = key.text, case .variant(let inner) = value else { continue }
            result[name] = inner
        }
        return result
    }
}
