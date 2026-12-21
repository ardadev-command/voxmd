/// One D-Bus message: a method call, its answer, or a signal.
public struct DBusMessage: Sendable, Equatable {
    public enum Kind: UInt8, Sendable {
        case methodCall = 1
        case methodReturn = 2
        case error = 3
        case signal = 4
    }

    public var kind: Kind
    public var flags: UInt8 = 0
    /// Set by the connection that sends the message.
    public var serial: UInt32 = 0
    public var path: String?
    public var interface: String?
    public var member: String?
    public var errorName: String?
    public var replySerial: UInt32?
    public var destination: String?
    /// Set by the message bus, so a receiver can rely on it.
    public var sender: String?
    public var body: [DBusValue]

    public init(kind: Kind, body: [DBusValue] = []) {
        self.kind = kind
        self.body = body
    }

    public static func methodCall(
        destination: String, path: String, interface: String, member: String, body: [DBusValue] = []
    ) -> DBusMessage {
        var message = DBusMessage(kind: .methodCall, body: body)
        message.destination = destination
        message.path = path
        message.interface = interface
        message.member = member
        return message
    }

    public static func signal(path: String, interface: String, member: String, body: [DBusValue] = []) -> DBusMessage {
        var message = DBusMessage(kind: .signal, body: body)
        message.path = path
        message.interface = interface
        message.member = member
        return message
    }

    // MARK: - Wire form

    /// Far more than anything voxmd asks for, and a bound on what another process can make it buffer.
    static let maximumLength = 1 << 24

    private enum Field: UInt8 {
        case path = 1, interface, member, errorName, replySerial, destination, sender, signature
    }

    package func encoded() throws -> [UInt8] {
        var bodyWriter = DBusWriter()
        for value in body { try bodyWriter.write(value) }

        var fields: [DBusValue] = []
        func add(_ field: Field, _ value: DBusValue?) {
            if let value { fields.append(.structure([.byte(field.rawValue), .variant(value)])) }
        }
        add(.path, path.map { .objectPath($0) })
        add(.interface, interface.map { .string($0) })
        add(.member, member.map { .string($0) })
        add(.errorName, errorName.map { .string($0) })
        add(.replySerial, replySerial.map { .uint32($0) })
        add(.destination, destination.map { .string($0) })
        add(.sender, sender.map { .string($0) })
        add(.signature, body.isEmpty ? nil : .signature(body.map(\.signature).joined()))

        var writer = DBusWriter()
        writer.append(UInt8(ascii: "l"))
        writer.append(kind.rawValue)
        writer.append(flags)
        writer.append(1)  // protocol version
        writer.append(integer: UInt32(bodyWriter.bytes.count))
        writer.append(integer: serial)
        try writer.write(.array(element: "(yv)", fields))
        writer.pad(to: 8)

        let bytes = writer.bytes + bodyWriter.bytes
        guard bytes.count <= Self.maximumLength else { throw DBusError.malformed("message too long") }
        return bytes
    }

    /// The length of the message that starts `bytes`, or nil while the fixed part of its header is incomplete.
    package static func encodedLength(of bytes: [UInt8]) throws -> Int? {
        guard bytes.count >= 16 else { return nil }
        let littleEndian = try byteOrder(bytes[0])
        var reader = DBusReader(bytes: bytes, littleEndian: littleEndian, offset: 4)
        let bodyLength = Int(try reader.integer(UInt32.self))
        _ = try reader.integer(UInt32.self)  // serial
        let fieldsLength = Int(try reader.integer(UInt32.self))
        guard bodyLength <= maximumLength, fieldsLength <= maximumLength else {
            throw DBusError.malformed("message too long")
        }
        let length = (16 + fieldsLength + 7) / 8 * 8 + bodyLength
        guard length <= maximumLength else { throw DBusError.malformed("message too long") }
        return length
    }

    private static func byteOrder(_ mark: UInt8) throws -> Bool {
        switch mark {
        case UInt8(ascii: "l"): true
        case UInt8(ascii: "B"): false
        default: throw DBusError.malformed("unknown byte order")
        }
    }

    /// Decodes exactly one message. Nil for a message type this version does not know, which is to be ignored.
    package static func decode(_ bytes: [UInt8]) throws -> DBusMessage? {
        guard try encodedLength(of: bytes) == bytes.count else { throw DBusError.malformed("wrong message length") }
        guard bytes[3] == 1 else { throw DBusError.malformed("unknown protocol version") }
        let littleEndian = try byteOrder(bytes[0])
        var reader = DBusReader(bytes: bytes, littleEndian: littleEndian, offset: 4)
        let bodyLength = Int(try reader.integer(UInt32.self))
        let serial = try reader.integer(UInt32.self)
        let fields = try reader.read("a(yv)")
        try reader.align(to: 8)

        guard let kind = Kind(rawValue: bytes[1]) else { return nil }
        var message = DBusMessage(kind: kind)
        message.flags = bytes[2]
        message.serial = serial
        var signature = ""
        for field in fields.elements ?? [] {
            guard let pair = field.elements, pair.count == 2,
                  case .byte(let code) = pair[0], case .variant(let value) = pair[1],
                  let name = Field(rawValue: code)  // unknown header fields are ignored
            else { continue }
            switch (name, value) {
            case (.path, .objectPath(let text)): message.path = text
            case (.interface, .string(let text)): message.interface = text
            case (.member, .string(let text)): message.member = text
            case (.errorName, .string(let text)): message.errorName = text
            case (.replySerial, .uint32(let number)): message.replySerial = number
            case (.destination, .string(let text)): message.destination = text
            case (.sender, .string(let text)): message.sender = text
            case (.signature, .signature(let text)): signature = text
            default: throw DBusError.malformed("a header field has the wrong type")
            }
        }

        let start = bytes.count - bodyLength
        guard reader.offset == start else { throw DBusError.malformed("wrong body length") }
        // Alignment inside the body counts from its start, which is a multiple of 8 either way.
        var body = DBusReader(bytes: Array(bytes[start...]), littleEndian: littleEndian)
        for type in try DBusWire.split(signature) { message.body.append(try body.read(type)) }
        guard body.offset == bodyLength else { throw DBusError.malformed("the body does not match its signature") }
        return message
    }
}
