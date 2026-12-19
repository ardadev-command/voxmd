import ArgumentParser
import VoxMDConfig
import VoxMDCore
import VoxMDPlatform

/// The configured hold-to-talk key in the form the current platform needs.
struct ConfiguredHotkey {
    let name: String
    #if os(macOS)
    let spec: HotkeySpec
    #else
    let key: EvdevKey
    #endif

    /// Starts watching the key. Throws a `HotkeyError` that says what to change when that is not possible.
    func makeMonitor() throws -> any HotkeyMonitor {
        #if os(macOS)
        return try MacHotkeyMonitor(spec: spec)
        #else
        return try EvdevHotkeyMonitor(key: key)
        #endif
    }
}

/// Parses `hotkey.key`, turning a bad value into a message that names the config key.
func parseHotkey(_ config: VoxMDConfig) throws -> ConfiguredHotkey {
    do {
        #if os(macOS)
        let spec = try HotkeySpec.parse(config.hotkey.key)
        return ConfiguredHotkey(name: spec.name, spec: spec)
        #else
        let key = try EvdevKey.parse(config.hotkey.key)
        return ConfiguredHotkey(name: key.name, key: key)
        #endif
    } catch {
        throw ValidationError("hotkey.key: \(error)")
    }
}

/// Where the daemon listens for `voxmd record`.
func controlSocketPath(_ config: VoxMDConfig) -> String {
    config.control.socketPath.isEmpty
        ? ControlSocket.defaultPath()
        : ConfigPaths.expand(config.control.socketPath).path
}
