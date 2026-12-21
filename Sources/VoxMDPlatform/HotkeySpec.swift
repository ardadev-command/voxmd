import Foundation

public enum HotkeyError: Error, Equatable, CustomStringConvertible {
    case unknownKey(String)
    case unsupportedOnThisPlatform(String)
    case permissionDenied
    case tapCreationFailed
    /// Linux: the keyboards in the input directory exist but this user may not read them.
    case noInputAccess(directory: String)
    /// Linux: no readable device offers the key.
    case noKeyboard(key: String, directory: String)
    /// Linux: the desktop portal cannot watch the shortcut, for the reason given.
    case portal(String)

    public var description: String {
        switch self {
        case .unknownKey(let name):
            "unknown hotkey \"\(name)\". Use a modifier such as right_option, left_control, right_command or fn, "
                + "a function key (f1 to f20 on macOS, f1 to f24 on Linux), or keycode:<number>. "
                + "On Linux evdev names such as KEY_RIGHTALT work too."
        case .unsupportedOnThisPlatform(let name):
            "the hotkey \"\(name)\" is not supported on this platform yet"
        case .permissionDenied:
            "voxmd is not allowed to observe the keyboard. In System Settings > Privacy & Security > Input Monitoring, "
                + "allow the app you run it from (for example Terminal), or, when launchd starts it, the voxmd program "
                + "itself (`voxmd service status` shows where it is). Then start voxmd again."
        case .tapCreationFailed:
            "the keyboard event tap could not be created"
        case .noInputAccess(let directory):
            "voxmd may not read the keyboards in \(directory). Add your user to the `input` group "
                + "(`sudo usermod -aG input $USER`) and log in again. Without that, bind `voxmd record toggle` to a "
                + "shortcut of your desktop instead."
        case .noKeyboard(let key, let directory):
            "no keyboard in \(directory) has the key \(key). Is the keyboard plugged in, and is the key name right?"
        case .portal(let reason):
            "the desktop portal cannot watch the shortcut: \(reason). Set hotkey.backend = \"evdev\", or bind "
                + "`voxmd record toggle` to a shortcut of your desktop instead."
        }
    }
}

/// A macOS hold-to-talk key: either a modifier (watched through modifier-flag changes) or a regular key.
public struct HotkeySpec: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// `deviceMask` is the left/right specific bit in the event flags that tells this modifier apart
        /// from its twin; it is 0 when the modifier has no twin and `genericMask` alone decides.
        case modifier(deviceMask: UInt64, genericMask: UInt64)
        case key
    }

    public var name: String
    public var keyCode: Int
    public var kind: Kind

    // Modifier flags as they appear in `CGEventFlags` (the device bits are the NX_DEVICE* masks).
    private static let shift: UInt64 = 0x0002_0000
    private static let control: UInt64 = 0x0004_0000
    private static let option: UInt64 = 0x0008_0000
    private static let command: UInt64 = 0x0010_0000
    private static let secondaryFn: UInt64 = 0x0080_0000

    private static let modifiers: [String: HotkeySpec] = {
        func modifier(_ name: String, _ code: Int, device: UInt64, generic: UInt64) -> (String, HotkeySpec) {
            (name, HotkeySpec(name: name, keyCode: code, kind: .modifier(deviceMask: device, genericMask: generic)))
        }
        return Dictionary(uniqueKeysWithValues: [
            modifier("left_control", 59, device: 0x0001, generic: control),
            modifier("left_shift", 56, device: 0x0002, generic: shift),
            modifier("right_shift", 60, device: 0x0004, generic: shift),
            modifier("left_command", 55, device: 0x0008, generic: command),
            modifier("right_command", 54, device: 0x0010, generic: command),
            modifier("left_option", 58, device: 0x0020, generic: option),
            modifier("right_option", 61, device: 0x0040, generic: option),
            modifier("right_control", 62, device: 0x2000, generic: control),
            modifier("fn", 63, device: 0, generic: secondaryFn),
        ])
    }()

    private static let functionKeyCodes: [Int] = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]

    private static let aliases: [String: String] = [
        "right_alt": "right_option", "left_alt": "left_option",
        "right_ctrl": "right_control", "left_ctrl": "left_control",
        "right_cmd": "right_command", "left_cmd": "left_command",
        "globe": "fn",
    ]

    /// Parses a config value such as `right_option`, `F13` or `keycode:105`.
    public static func parse(_ text: String) throws -> HotkeySpec {
        let normalized = text.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")

        let name = aliases[normalized] ?? normalized
        if let modifier = modifiers[name] { return modifier }

        if name.hasPrefix("f"), let number = Int(name.dropFirst()), (1...functionKeyCodes.count).contains(number) {
            return HotkeySpec(name: name, keyCode: functionKeyCodes[number - 1], kind: .key)
        }
        if name.hasPrefix("keycode:"), let code = Int(name.dropFirst("keycode:".count)), (0...127).contains(code) {
            return HotkeySpec(name: name, keyCode: code, kind: .key)
        }
        if name.hasPrefix("key_") {
            // Linux evdev names are valid configuration, just not usable here.
            throw HotkeyError.unsupportedOnThisPlatform(text)
        }
        throw HotkeyError.unknownKey(text)
    }

    /// Whether a modifier-flags change carries this key as held. Only meaningful for `.modifier` keys.
    public func isHeld(flags: UInt64) -> Bool {
        guard case .modifier(let deviceMask, let genericMask) = kind else { return false }
        return deviceMask != 0 ? flags & deviceMask != 0 : flags & genericMask != 0
    }
}
