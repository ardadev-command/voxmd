import Testing
@testable import VoxMDPlatform

@Suite struct HotkeySpecTests {
    @Test func parsesModifierNamesAndAliases() throws {
        let right = try HotkeySpec.parse("right_option")
        #expect(right.keyCode == 61)
        #expect(try HotkeySpec.parse("Right-Alt") == right)
        #expect(try HotkeySpec.parse(" RIGHT OPTION ") == right)
        #expect(try HotkeySpec.parse("fn").keyCode == 63)
        #expect(try HotkeySpec.parse("right_cmd").keyCode == 54)
    }

    @Test func parsesFunctionAndRawKeys() throws {
        #expect(try HotkeySpec.parse("f13") == HotkeySpec(name: "f13", keyCode: 105, kind: .key))
        #expect(try HotkeySpec.parse("F1").keyCode == 122)
        #expect(try HotkeySpec.parse("f20").keyCode == 90)
        #expect(try HotkeySpec.parse("keycode:96").keyCode == 96)
    }

    @Test func rejectsWhatItCannotUse() {
        #expect(throws: HotkeyError.unknownKey("f21")) { try HotkeySpec.parse("f21") }
        #expect(throws: HotkeyError.unknownKey("banana")) { try HotkeySpec.parse("banana") }
        #expect(throws: HotkeyError.unknownKey("keycode:200")) { try HotkeySpec.parse("keycode:200") }
        #expect(throws: HotkeyError.unsupportedOnThisPlatform("KEY_RIGHTALT")) { try HotkeySpec.parse("KEY_RIGHTALT") }
    }

    @Test func tellsTheLeftModifierFromTheRightOne() throws {
        let right = try HotkeySpec.parse("right_option")
        let optionFlag: UInt64 = 0x0008_0000
        #expect(right.isHeld(flags: optionFlag | 0x40))        // right option down
        #expect(!right.isHeld(flags: optionFlag | 0x20))       // only left option down
        #expect(!right.isHeld(flags: 0))
        // Both options down, then the right one is released: the left one keeps the generic flag set.
        #expect(!right.isHeld(flags: optionFlag | 0x20))
    }

    @Test func fnUsesTheGenericFlag() throws {
        let fn = try HotkeySpec.parse("fn")
        #expect(fn.isHeld(flags: 0x0080_0000))
        #expect(!fn.isHeld(flags: 0))
    }

    @Test func regularKeysAreNeverHeldByFlags() throws {
        #expect(!(try HotkeySpec.parse("f13")).isHeld(flags: UInt64.max))
    }
}
