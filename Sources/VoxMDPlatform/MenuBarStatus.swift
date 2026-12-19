import Foundation
import VoxMDCore

/// What the menu-bar icon and its menu say for a given activity. Pure, so it is tested without a desktop.
public struct MenuBarStatus: Sendable, Equatable {
    public enum Icon: String, Sendable, Equatable {
        case idle = "mic"
        case recording = "mic.fill"
        case processing = "waveform"
    }

    public var icon: Icon
    public var title: String
    /// The text of the "start / stop" menu item.
    public var toggleTitle: String

    public init(_ activity: CoordinatorActivity) {
        if activity.isRecording {
            icon = .recording
            title = "Recording…"
            toggleTitle = "Stop Recording"
        } else if activity.queued > 0 {
            icon = .processing
            title = activity.queued == 1 ? "Filing 1 recording…" : "Filing \(activity.queued) recordings…"
            toggleTitle = "Start Recording"
        } else {
            icon = .idle
            title = "Ready"
            toggleTitle = "Start Recording"
        }
    }

    /// The line under the status for the result of the last recording, shortened to fit a menu.
    public static func lastResultLine(_ text: String, limit: Int = 70) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "Last: " + (flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat)
    }
}
