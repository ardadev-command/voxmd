import Foundation

/// The wire format of the D-Bus specification: every value starts at a multiple of its alignment, counted from
/// the start of the message.
enum DBusWire {
    static let maximumArrayLength = 1 << 26
    static let maximumSignatureLength = 255
    /// How deeply containers, variants included, may nest.
    static let maximumDepth = 64

    static func alignment(of signature: String) -> Int {
        switch signature.utf8.first {
        case UInt8(ascii: "y"), UInt8(ascii: "g"), UInt8(ascii: "v"): 1
        case UInt8(ascii: "n"), UInt8(ascii: "q"): 2
        case UInt8(ascii: "x"), UInt8(ascii: "t"), UInt8(ascii: "d"), UInt8(ascii: "("), UInt8(ascii: "{"): 8
        default: 4
        }
    }

    /// Splits a signature into its complete types: `sa{sv}u` is `s`, `a{sv}` and `u`.
    static func split(_ signature: some StringProtocol) throws -> [String] {
        let codes = Array(signature.utf8)
        guard codes.count <= maximumSignatureLength else { throw DBusError.malformed("signature too long") }
        var types: [String] = []
        var index = 0
        while index < codes.count {
            let end = try endOfType(codes, from: index, depth: 0)
            types.append(String(decoding: codes[index..<end], as: UTF8.self))
            index = end
        }
        return types
    }

    private static let basicCodes = Set("ybnqiuxtdsogh".utf8)

    private static func endOfType(_ codes: [UInt8], from start: Int, depth: Int) throws -> Int {
        let invalid = DBusError.malformed("invalid signature")
        guard start < codes.count, depth < maximumDepth else { throw invalid }
        let code = codes[start]
        if basicCodes.contains(code) || code == UInt8(ascii: "v") { return start + 1 }

        if code == UInt8(ascii: "a") {
            // A dictionary entry is only allowed as the element of an array.
            guard start + 1 < codes.count, codes[start + 1] == UInt8(ascii: "{") else {
                return try endOfType(codes, from: start + 1, depth: depth + 1)
            }
            guard start + 2 < codes.count, basicCodes.contains(codes[start + 2]) else { throw invalid }
            let end = try endOfType(codes, from: start + 3, depth: depth + 1)
            guard end < codes.count, codes[end] == UInt8(ascii: "}") else { throw invalid }
            return end + 1
        }
        if code == UInt8(ascii: "(") {
            var index = start + 1
            while index < codes.count, codes[index] != UInt8(ascii: ")") {
                index = try endOfType(codes, from: index, depth: depth + 1)
            }
            guard index < codes.count, index > start + 1 else { throw invalid }
            return index + 1
        }
        throw invalid
    }
}

/// Marshals values, little-endian.
struct DBusWriter {
    private(set) var bytes: [UInt8] = []

    mutating func pad(to alignment: Int) {
        while bytes.count % alignment != 0 { bytes.append(0) }
    }

    mutating func append(_ byte: UInt8) {
        bytes.append(byte)
    }

    mutating func append<T: FixedWidthInteger>(integer value: T) {
        pad(to: MemoryLayout<T>.size)
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    mutating func write(_ value: DBusValue, depth: Int = 0) throws {
        guard depth < DBusWire.maximumDepth else { throw DBusError.malformed("values nest too deeply") }
        switch value {
        case .byte(let v): bytes.append(v)
        case .boolean(let v): append(integer: UInt32(v ? 1 : 0))
        case .int16(let v): append(integer: v)
        case .uint16(let v): append(integer: v)
        case .int32(let v): append(integer: v)
        case .uint32(let v), .unixFD(let v): append(integer: v)
        case .int64(let v): append(integer: v)
        case .uint64(let v): append(integer: v)
        case .double(let v): append(integer: v.bitPattern)
        case .string(let text), .objectPath(let text):
            guard !text.utf8.contains(0) else { throw DBusError.malformed("a string holds a NUL byte") }
            append(integer: UInt32(text.utf8.count))
            bytes.append(contentsOf: text.utf8)
            bytes.append(0)
        case .signature(let text):
            guard text.utf8.count <= DBusWire.maximumSignatureLength, !text.utf8.contains(0) else {
                throw DBusError.malformed("signature too long")
            }
            bytes.append(UInt8(text.utf8.count))
            bytes.append(contentsOf: text.utf8)
            bytes.append(0)
        case .array(let element, let elements):
            append(integer: UInt32(0))  // the length, filled in below
            let lengthAt = bytes.count - 4
            // The padding up to the first element is not part of the length, and is there even without elements.
            pad(to: DBusWire.alignment(of: element))
            let start = bytes.count
            for item in elements {
                guard item.signature == element else {
                    throw DBusError.malformed("an array of \(element) holds a \(item.signature)")
                }
                try write(item, depth: depth + 1)
            }
            let length = bytes.count - start
            guard length <= DBusWire.maximumArrayLength else { throw DBusError.malformed("array too long") }
            withUnsafeBytes(of: UInt32(length).littleEndian) { bytes.replaceSubrange(lengthAt..<lengthAt + 4, with: $0) }
        case .structure(let fields):
            guard !fields.isEmpty else { throw DBusError.malformed("a structure needs a field") }
            pad(to: 8)
            for field in fields { try write(field, depth: depth + 1) }
        case .dictEntry(let key, let value):
            pad(to: 8)
            try write(key, depth: depth + 1)
            try write(value, depth: depth + 1)
        case .variant(let inner):
            try write(.signature(inner.signature), depth: depth + 1)
            try write(inner, depth: depth + 1)
        }
    }
}

/// Unmarshals values of either byte order. Everything it reads is checked: the data comes from another process.
struct DBusReader {
    private let bytes: [UInt8]
    private let littleEndian: Bool
    private(set) var offset: Int

    init(bytes: [UInt8], littleEndian: Bool, offset: Int = 0) {
        self.bytes = bytes
        self.littleEndian = littleEndian
        self.offset = offset
    }

    mutating func align(to alignment: Int) throws {
        let aligned = (offset + alignment - 1) / alignment * alignment
        guard aligned <= bytes.count else { throw DBusError.malformed("data ends inside padding") }
        offset = aligned
    }

    private mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count - offset else { throw DBusError.malformed("data ends too early") }
        defer { offset += count }
        return bytes[offset..<offset + count]
    }

    mutating func integer<T: FixedWidthInteger>(_: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        try align(to: size)
        var value: T = 0
        for (index, byte) in try take(size).enumerated() {
            value |= T(truncatingIfNeeded: byte) << (8 * (littleEndian ? index : size - 1 - index))
        }
        return value
    }

    private mutating func text(length: Int) throws -> String {
        let content = try take(length)
        guard try take(1).first == 0, !content.contains(0), let text = String(bytes: content, encoding: .utf8) else {
            throw DBusError.malformed("invalid string")
        }
        return text
    }

    /// Reads one value of the complete type `signature`.
    mutating func read(_ signature: String, depth: Int = 0) throws -> DBusValue {
        guard depth < DBusWire.maximumDepth else { throw DBusError.malformed("values nest too deeply") }
        switch signature.utf8.first {
        case UInt8(ascii: "y"): return .byte(try integer(UInt8.self))
        case UInt8(ascii: "b"):
            switch try integer(UInt32.self) {
            case 0: return .boolean(false)
            case 1: return .boolean(true)
            default: throw DBusError.malformed("a boolean is neither 0 nor 1")
            }
        case UInt8(ascii: "n"): return .int16(try integer(Int16.self))
        case UInt8(ascii: "q"): return .uint16(try integer(UInt16.self))
        case UInt8(ascii: "i"): return .int32(try integer(Int32.self))
        case UInt8(ascii: "u"): return .uint32(try integer(UInt32.self))
        case UInt8(ascii: "h"): return .unixFD(try integer(UInt32.self))
        case UInt8(ascii: "x"): return .int64(try integer(Int64.self))
        case UInt8(ascii: "t"): return .uint64(try integer(UInt64.self))
        case UInt8(ascii: "d"): return .double(Double(bitPattern: try integer(UInt64.self)))
        case UInt8(ascii: "s"): return .string(try text(length: Int(try integer(UInt32.self))))
        case UInt8(ascii: "o"): return .objectPath(try text(length: Int(try integer(UInt32.self))))
        case UInt8(ascii: "g"): return .signature(try text(length: Int(try integer(UInt8.self))))
        case UInt8(ascii: "v"):
            let types = try DBusWire.split(try text(length: Int(try integer(UInt8.self))))
            guard types.count == 1 else { throw DBusError.malformed("a variant needs exactly one type") }
            return .variant(try read(types[0], depth: depth + 1))
        case UInt8(ascii: "a"):
            let element = String(signature.dropFirst())
            let length = Int(try integer(UInt32.self))
            guard length <= DBusWire.maximumArrayLength else { throw DBusError.malformed("array too long") }
            try align(to: DBusWire.alignment(of: element))
            guard length <= bytes.count - offset else { throw DBusError.malformed("data ends inside an array") }
            let end = offset + length
            var elements: [DBusValue] = []
            while offset < end { elements.append(try read(element, depth: depth + 1)) }
            guard offset == end else { throw DBusError.malformed("an array element crosses the end of its array") }
            return .array(element: element, elements)
        case UInt8(ascii: "("):
            try align(to: 8)
            var fields: [DBusValue] = []
            for type in try DBusWire.split(signature.dropFirst().dropLast()) {
                fields.append(try read(type, depth: depth + 1))
            }
            return .structure(fields)
        case UInt8(ascii: "{"):
            try align(to: 8)
            let types = try DBusWire.split(signature.dropFirst().dropLast())
            guard types.count == 2 else { throw DBusError.malformed("a dictionary entry needs a key and a value") }
            let key = try read(types[0], depth: depth + 1)
            return .dictEntry(key: key, value: try read(types[1], depth: depth + 1))
        default:
            throw DBusError.malformed("invalid signature")
        }
    }
}
