import Testing
@testable import VoxMDDBus

@Suite struct SignatureTests {
    @Test func splitsIntoCompleteTypes() throws {
        #expect(try DBusWire.split("sa{sv}u(ost)aaiv") == ["s", "a{sv}", "u", "(ost)", "aai", "v"])
        #expect(try DBusWire.split("") == [])
    }

    @Test(arguments: ["a", "(", "()", "(s", "{sv}", "a{vs}", "a{s}", "a{sss}", "z", "s)", String(repeating: "a", count: 70) + "s"])
    func rejectsWhatIsNotASignature(_ signature: String) {
        #expect(throws: DBusError.self) { try DBusWire.split(signature) }
    }
}

@Suite struct MessageTests {
    /// A `Hello` call as the specification lays it out, written by hand so that the encoder is not judged by
    /// its own decoder.
    @Test func decodesABigEndianMessage() throws {
        var bytes: [UInt8] = [UInt8(ascii: "B"), 2, 0, 1, 0, 0, 0, 11, 0, 0, 0, 9, 0, 0, 0, 15]
        bytes += [5, 1, UInt8(ascii: "u"), 0, 0, 0, 0, 1]  // REPLY_SERIAL = 1
        bytes += [8, 1, UInt8(ascii: "g"), 0, 1, UInt8(ascii: "s"), 0, 0]  // SIGNATURE = s
        bytes += [0, 0, 0, 6] + Array(":1.999".utf8) + [0]

        let message = try #require(try DBusMessage.decode(bytes))
        #expect(message.kind == .methodReturn)
        #expect(message.serial == 9)
        #expect(message.replySerial == 1)
        #expect(message.body == [.string(":1.999")])
    }

    @Test func encodesTheFixedHeaderAndPadsTheBody() throws {
        var message = DBusMessage.signal(path: "/a", interface: "b.c", member: "D", body: [.byte(7), .uint64(1)])
        message.serial = 3
        let bytes = try message.encoded()
        #expect(Array(bytes.prefix(4)) == [UInt8(ascii: "l"), 4, 0, 1])
        #expect(Array(bytes[4..<12]) == [16, 0, 0, 0, 3, 0, 0, 0])  // body length, serial
        #expect((bytes.count - 16) % 8 == 0)
        #expect(Array(bytes.suffix(16)) == [7, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
    }

    static let everything: [DBusValue] = [
        .byte(255), .boolean(true), .int16(-2), .uint16(65535), .int32(-3), .uint32(4), .int64(.min),
        .uint64(.max), .double(-1.5), .string("ç ğ ş"), .objectPath("/org/example"), .signature("a{sv}"),
        .array(element: "s", []),
        .array(element: "t", []),
        .array(element: "(sa{sv})", [
            .structure([.string("push-to-talk"), .vardict([("description", .string("Hold to talk"))])]),
        ]),
        .variant(.variant(.array(element: "ay", [.array(element: "y", [.byte(1), .byte(2), .byte(3)])]))),
        .vardict([]),
    ]

    @Test func everyTypeSurvivesARoundTrip() throws {
        var message = DBusMessage.methodCall(
            destination: "org.example", path: "/org/example", interface: "org.example.I", member: "M",
            body: Self.everything
        )
        message.serial = 12
        #expect(try DBusMessage.decode(try message.encoded()) == message)
    }

    @Test func reportsTheLengthOnceTheHeaderStartIsThere() throws {
        var message = DBusMessage.signal(path: "/a", interface: "b.c", member: "D", body: [.string("x")])
        message.serial = 1
        let bytes = try message.encoded()
        #expect(try DBusMessage.encodedLength(of: Array(bytes.prefix(15))) == nil)
        #expect(try DBusMessage.encodedLength(of: Array(bytes.prefix(16))) == bytes.count)
    }

    @Test func refusesValuesThatCannotBeSent() {
        for body in [DBusValue.array(element: "s", [.uint32(1)]), .string("a\0b"), .structure([])] {
            let message = DBusMessage.signal(path: "/a", interface: "b.c", member: "D", body: [body])
            #expect(throws: DBusError.self) { try message.encoded() }
        }
    }

    /// Whatever another process sends, decoding throws or succeeds; it never traps.
    @Test func survivesDamagedInput() throws {
        var message = DBusMessage.signal(path: "/org/example", interface: "a.b", member: "C", body: Self.everything)
        message.serial = 1
        let good = try message.encoded()
        var generator = SeededGenerator(seed: 42)
        for _ in 0..<20_000 {
            var bytes = good
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            if Bool.random(using: &generator) {
                bytes = Array(bytes.prefix(Int.random(in: 0..<bytes.count, using: &generator)))
            }
            _ = try? DBusMessage.decode(bytes)
        }
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
