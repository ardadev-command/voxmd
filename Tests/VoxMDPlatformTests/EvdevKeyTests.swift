import Testing
@testable import VoxMDPlatform

@Suite struct EvdevKeyTests {
    @Test func parsesKernelNamesInAnyCase() throws {
        #expect(try EvdevKey.parse("KEY_RIGHTALT") == EvdevKey(name: "KEY_RIGHTALT", code: 100))
        #expect(try EvdevKey.parse("key_rightalt").code == 100)
        #expect(try EvdevKey.parse(" KEY_LEFTMETA ").code == 125)
        #expect(try EvdevKey.parse("KEY_CAPSLOCK").code == 58)
    }

    @Test func functionKeysCoverTheWholeRange() throws {
        #expect(try EvdevKey.parse("KEY_F1").code == 59)
        #expect(try EvdevKey.parse("KEY_F10").code == 68)
        #expect(try EvdevKey.parse("KEY_F11").code == 87)
        #expect(try EvdevKey.parse("KEY_F12").code == 88)
        #expect(try EvdevKey.parse("KEY_F13").code == 183)
        #expect(try EvdevKey.parse("f24").code == 194)
        #expect(throws: HotkeyError.unknownKey("f25")) { try EvdevKey.parse("f25") }
    }

    @Test func acceptsTheMacOSSpellingsSoOneConfigServesBothSystems() throws {
        #expect(try EvdevKey.parse("right_option").name == "KEY_RIGHTALT")
        #expect(try EvdevKey.parse("Right-Alt").name == "KEY_RIGHTALT")
        #expect(try EvdevKey.parse("left_control").name == "KEY_LEFTCTRL")
        #expect(try EvdevKey.parse("right_command").name == "KEY_RIGHTMETA")
        #expect(try EvdevKey.parse("fn").name == "KEY_FN")
        #expect(try EvdevKey.parse("f13").name == "KEY_F13")
    }

    @Test func acceptsARawKernelCode() throws {
        #expect(try EvdevKey.parse("keycode:183") == EvdevKey(name: "keycode:183", code: 183))
        #expect(try EvdevKey.parse("KEYCODE:767").code == 767)
        for bad in ["keycode:0", "keycode:768", "keycode:-1", "keycode:x", "keycode:"] {
            #expect(throws: HotkeyError.unknownKey(bad)) { try EvdevKey.parse(bad) }
        }
    }

    @Test func rejectsUnknownNames() {
        #expect(throws: HotkeyError.unknownKey("banana")) { try EvdevKey.parse("banana") }
        #expect(throws: HotkeyError.unknownKey("KEY_NOPE")) { try EvdevKey.parse("KEY_NOPE") }
        #expect(throws: HotkeyError.unknownKey("")) { try EvdevKey.parse("") }
    }

    @Test func everyKnownNameParsesBackToItself() throws {
        for name in EvdevKey.knownNames {
            #expect(try EvdevKey.parse(name).name == name)
        }
    }

    @Test func onlyFunctionKeysAreSuggestedToThePortal() throws {
        #expect(try EvdevKey.parse("f13").portalTrigger == "F13")
        #expect(try EvdevKey.parse("KEY_F1").portalTrigger == "F1")
        #expect(try EvdevKey.parse("right_option").portalTrigger == nil)
        #expect(try EvdevKey.parse("fn").portalTrigger == nil)
    }
}
