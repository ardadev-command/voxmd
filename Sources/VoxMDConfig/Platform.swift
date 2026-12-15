import Foundation

/// The operating-system families voxmd supports; it only affects default paths and key names.
public enum Platform: Sendable, Equatable {
    case macOS
    case linux

    public static var current: Platform {
        #if os(macOS)
        .macOS
        #else
        .linux
        #endif
    }

    var defaultHotkey: String {
        switch self {
        case .macOS: "right_option"
        case .linux: "KEY_RIGHTALT"
        }
    }

    var defaultModelPath: String {
        switch self {
        case .macOS: "~/Library/Application Support/voxmd/models/ggml-large-v3-turbo-q5_0.bin"
        case .linux: "~/.local/share/voxmd/models/ggml-large-v3-turbo-q5_0.bin"
        }
    }
}

public enum ConfigPaths {
    /// Location of `config.toml`: `~/Library/Application Support/voxmd` on macOS,
    /// `$XDG_CONFIG_HOME/voxmd` (default `~/.config/voxmd`) on Linux.
    public static func configFile(
        platform: Platform = .current,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        switch platform {
        case .macOS:
            return home.appendingPathComponent("Library/Application Support/voxmd/config.toml")
        case .linux:
            if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
                return URL(fileURLWithPath: xdg).appendingPathComponent("voxmd/config.toml")
            }
            return home.appendingPathComponent(".config/voxmd/config.toml")
        }
    }

    /// Expands a leading `~` (alone or followed by `/`) to the home directory.
    public static func expand(
        _ path: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        return URL(fileURLWithPath: path)
    }
}
