#if os(macOS)
import ApplicationServices
import AVFoundation
import Foundation

func macInputMonitoring() -> PermissionStatus {
    CGPreflightListenEventAccess() ? .granted : .denied
}

func macMicrophone() -> PermissionStatus {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: .granted
    case .notDetermined: .notDetermined
    default: .denied
    }
}

extension Permissions {
    /// Shows the system prompts for whatever has not been decided yet and waits for the microphone answer.
    /// Input Monitoring cannot be answered inline: the user toggles it in System Settings.
    public static func request() async {
        if macInputMonitoring() == .denied { _ = CGRequestListenEventAccess() }
        if macMicrophone() == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
    }
}
#endif
