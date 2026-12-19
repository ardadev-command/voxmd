import Foundation
import VoxMDCore

/// Plays short sounds and shows desktop notifications on Linux through the usual freedesktop programs:
/// `notify-send` (libnotify) and `canberra-gtk-play` (libcanberra), looked up in `PATH` each time. A system
/// without them stays silent; feedback is best effort and never an error for the recording.
public struct LinuxNotifier: Notifier {
    public var sounds: Bool
    public var notifications: Bool

    public init(sounds: Bool = true, notifications: Bool = true) {
        self.sounds = sounds
        self.notifications = notifications
    }

    /// Event names from the freedesktop sound naming specification.
    static func soundName(for sound: FeedbackPlan.Sound) -> String {
        switch sound {
        case .start: "message-new-instant"
        case .stop: "message"
        case .success: "complete"
        case .failure: "dialog-error"
        }
    }

    /// `notify-send` arguments. The text follows `--`, so a note that starts with a dash is not read as an option.
    static func notificationArguments(_ text: String) -> [String] {
        ["--app-name=VoxMD", "--icon=audio-input-microphone", "--", "VoxMD", text]
    }

    public func notify(_ event: NotifierEvent) async {
        let plan = FeedbackPlan(for: event)
        if sounds, let sound = plan.sound, let player = Launch.find("canberra-gtk-play") {
            Launch.detached(player, ["--id=\(Self.soundName(for: sound))", "--description=VoxMD"])
        }
        if notifications, let text = plan.notification, let sender = Launch.find("notify-send") {
            Launch.detached(sender, Self.notificationArguments(text))
        }
    }

    /// Which of the helper programs are installed, for `voxmd doctor`.
    public static func availability() -> (notifications: Bool, sounds: Bool) {
        (Launch.find("notify-send") != nil, Launch.find("canberra-gtk-play") != nil)
    }
}
