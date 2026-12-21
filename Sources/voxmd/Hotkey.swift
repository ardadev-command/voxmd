import ArgumentParser
import Foundation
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
    let backend: VoxMDConfig.Hotkey.Backend
    /// What to suggest to the desktop when the portal watches the shortcut.
    let portalTrigger: String?
    #endif

    /// Starts watching the key. Throws a `HotkeyError` that says what to change when that is not possible.
    func makeMonitor() throws -> any HotkeyMonitor {
        #if os(macOS)
        return try MacHotkeyMonitor(spec: spec)
        #else
        switch backend {
        case .evdev: return try EvdevHotkeyMonitor(key: key)
        case .portal: return try makePortalMonitor()
        }
        #endif
    }

    #if os(Linux)
    private func makePortalMonitor() throws -> any HotkeyMonitor {
        // The portal only gives shortcuts to applications it can name, and it names them by this file.
        do {
            if try PortalDesktopEntry.install(executable: try currentExecutablePath()) {
                printError("wrote \(PortalDesktopEntry.url().path), which tells the desktop portal what voxmd is")
            }
        } catch {
            printError("warning: could not write \(PortalDesktopEntry.url().path): \(error)")
        }
        return try PortalHotkeyMonitor(preferredTrigger: portalTrigger) { notice in
            if case .bound = notice {
                printError("\(notice)")
            } else {
                printError("warning: \(notice)")
            }
        }
    }
    #endif
}

/// Parses `hotkey.key`, turning a bad value into a message that names the config key.
func parseHotkey(_ config: VoxMDConfig) throws -> ConfiguredHotkey {
    do {
        #if os(macOS)
        let spec = try HotkeySpec.parse(config.hotkey.key)
        return ConfiguredHotkey(name: spec.name, spec: spec)
        #else
        let key = try EvdevKey.parse(config.hotkey.key)
        let trigger = config.hotkey.portalTrigger.isEmpty ? key.portalTrigger : config.hotkey.portalTrigger
        return ConfiguredHotkey(
            name: config.hotkey.backend == .portal ? "the VoxMD shortcut of your desktop" : key.name,
            key: key, backend: config.hotkey.backend, portalTrigger: trigger
        )
        #endif
    } catch {
        throw ValidationError("hotkey.key: \(error)")
    }
}

#if os(Linux)
/// The path of the running program, for files that start it again.
func currentExecutablePath() throws -> String {
    let resolved = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().path
    guard FileManager.default.isExecutableFile(atPath: resolved) else {
        throw ValidationError("Could not find this program's own path. Run it with its full path.")
    }
    return resolved
}
#endif

/// Where the daemon listens for `voxmd record`.
func controlSocketPath(_ config: VoxMDConfig) -> String {
    config.control.socketPath.isEmpty
        ? ControlSocket.defaultPath()
        : ConfigPaths.expand(config.control.socketPath).path
}
