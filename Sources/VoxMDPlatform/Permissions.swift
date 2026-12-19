import Foundation

public enum PermissionStatus: Sendable, Equatable {
    case granted
    case denied
    /// macOS has not asked yet.
    case notDetermined
}

/// The privacy permissions live recording needs. On macOS they belong to the app that launched voxmd
/// (Terminal, or the launchd job's program), not to voxmd itself.
public enum Permissions {
    #if os(macOS)
    public static func inputMonitoring() -> PermissionStatus {
        macInputMonitoring()
    }

    public static func microphone() -> PermissionStatus {
        macMicrophone()
    }
    #else
    public static func inputMonitoring() -> PermissionStatus { .granted }
    public static func microphone() -> PermissionStatus { .granted }
    #endif
}
