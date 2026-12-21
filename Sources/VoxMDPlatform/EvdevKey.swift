import Foundation

/// A Linux hold-to-talk key, named the way `linux/input-event-codes.h` names it (`KEY_RIGHTALT`).
/// Pure Swift, so the names can be parsed and checked on any platform.
public struct EvdevKey: Sendable, Equatable {
    public var name: String
    public var code: Int

    public init(name: String, code: Int) {
        self.name = name
        self.code = code
    }

    /// `KEY_MAX` of the kernel headers.
    public static let maximumCode = 0x2ff

    private static let table: [String: Int] = {
        var codes: [String: Int] = [
            "KEY_ESC": 1,
            "KEY_LEFTCTRL": 29, "KEY_LEFTSHIFT": 42, "KEY_RIGHTSHIFT": 54, "KEY_LEFTALT": 56,
            "KEY_CAPSLOCK": 58, "KEY_NUMLOCK": 69, "KEY_SCROLLLOCK": 70,
            "KEY_RIGHTCTRL": 97, "KEY_SYSRQ": 99, "KEY_RIGHTALT": 100,
            "KEY_PAUSE": 119, "KEY_LEFTMETA": 125, "KEY_RIGHTMETA": 126, "KEY_COMPOSE": 127,
            "KEY_MENU": 139, "KEY_MICMUTE": 248, "KEY_FN": 0x1d0,
            "KEY_INSERT": 110, "KEY_DELETE": 111, "KEY_HOME": 102, "KEY_END": 107,
            "KEY_PAGEUP": 104, "KEY_PAGEDOWN": 109,
            "KEY_F11": 87, "KEY_F12": 88,
        ]
        for number in 1...10 { codes["KEY_F\(number)"] = 58 + number }
        for number in 13...24 { codes["KEY_F\(number)"] = 170 + number }
        return codes
    }()

    /// The macOS spellings, so one config file can serve both systems. The Option key is Alt on Linux and
    /// Command is the Super (meta) key.
    private static let aliases: [String: String] = [
        "RIGHT_OPTION": "KEY_RIGHTALT", "RIGHT_ALT": "KEY_RIGHTALT", "ALTGR": "KEY_RIGHTALT",
        "LEFT_OPTION": "KEY_LEFTALT", "LEFT_ALT": "KEY_LEFTALT",
        "RIGHT_CONTROL": "KEY_RIGHTCTRL", "RIGHT_CTRL": "KEY_RIGHTCTRL",
        "LEFT_CONTROL": "KEY_LEFTCTRL", "LEFT_CTRL": "KEY_LEFTCTRL",
        "RIGHT_SHIFT": "KEY_RIGHTSHIFT", "LEFT_SHIFT": "KEY_LEFTSHIFT",
        "RIGHT_COMMAND": "KEY_RIGHTMETA", "RIGHT_CMD": "KEY_RIGHTMETA", "RIGHT_SUPER": "KEY_RIGHTMETA",
        "LEFT_COMMAND": "KEY_LEFTMETA", "LEFT_CMD": "KEY_LEFTMETA", "LEFT_SUPER": "KEY_LEFTMETA",
        "FN": "KEY_FN", "GLOBE": "KEY_FN",
        "CAPS_LOCK": "KEY_CAPSLOCK", "SCROLL_LOCK": "KEY_SCROLLLOCK",
    ]

    /// Parses a config value such as `KEY_RIGHTALT`, `right_option`, `f13` or `keycode:183`.
    public static func parse(_ text: String) throws -> EvdevKey {
        let normalized = text.trimmingCharacters(in: .whitespaces).uppercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")

        if normalized.hasPrefix("KEYCODE:") {
            guard let code = Int(normalized.dropFirst("KEYCODE:".count)), (1...maximumCode).contains(code) else {
                throw HotkeyError.unknownKey(text)
            }
            return EvdevKey(name: "keycode:\(code)", code: code)
        }

        var name = aliases[normalized] ?? normalized
        if !name.hasPrefix("KEY_") { name = "KEY_" + name }
        if let code = table[name] { return EvdevKey(name: name, code: code) }
        throw HotkeyError.unknownKey(text)
    }

    /// The key as the portal's shortcut syntax writes it, for suggesting it to the desktop. Only function keys:
    /// that syntax has no way to name a modifier on its own, and other keys alone make poor shortcuts.
    public var portalTrigger: String? {
        let short = name.dropFirst("KEY_".count)
        guard name.hasPrefix("KEY_F"), let number = Int(short.dropFirst()), (1...24).contains(number) else { return nil }
        return String(short)
    }

    /// The names `parse` accepts directly, for messages.
    public static var knownNames: [String] { table.keys.sorted() }
}
