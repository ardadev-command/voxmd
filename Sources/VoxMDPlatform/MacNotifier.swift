import Foundation
import VoxMDCore

/// Plays short system sounds and shows notifications for what the daemon is doing.
///
/// A plain command-line program has no bundle, so `UNUserNotificationCenter` is not available to it;
/// `osascript` and `afplay`, which ship with macOS, are used instead. Feedback is best effort: a failure to
/// show it is never an error for the recording.
public struct MacNotifier: Notifier {
    public var sounds: Bool
    public var notifications: Bool

    public init(sounds: Bool = true, notifications: Bool = true) {
        self.sounds = sounds
        self.notifications = notifications
    }

    public func notify(_ event: NotifierEvent) async {
        let plan = FeedbackPlan(for: event)
        if sounds, let sound = plan.sound {
            Self.launch("/usr/bin/afplay", ["/System/Library/Sounds/\(sound.rawValue).aiff"])
        }
        if notifications, let text = plan.notification {
            // The text travels as an argument, never inside the script, so it cannot be interpreted as code.
            Self.launch("/usr/bin/osascript", [
                "-e", "on run argv",
                "-e", "display notification (item 1 of argv) with title \"VoxMD\"",
                "-e", "end run",
                text,
            ])
        }
    }

    private static func launch(_ path: String, _ arguments: [String]) {
        guard FileManager.default.isExecutableFile(atPath: path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()  // not awaited: feedback must never delay recording
    }
}
