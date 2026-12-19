import Foundation
import VoxMDCore

/// What the user should see and hear for a `NotifierEvent`. Pure, so it can be tested without a desktop.
public struct FeedbackPlan: Sendable, Equatable {
    public enum Sound: String, Sendable, Equatable {
        case start = "Tink"
        case stop = "Pop"
        case success = "Glass"
        case failure = "Basso"
    }

    public var sound: Sound?
    public var notification: String?

    public init(sound: Sound? = nil, notification: String? = nil) {
        self.sound = sound
        self.notification = notification
    }

    public init(for event: NotifierEvent) {
        switch event {
        case .recordingStarted:
            self.init(sound: .start)
        case .recordingStopped:
            self.init(sound: .stop)
        case .recordingDiscarded(.tooShort):
            self.init()
        case .recordingDiscarded(.empty):
            self.init(sound: .failure, notification: "No audio was captured. Is the microphone muted?")
        case .stored(let count):
            self.init(sound: .success, notification: "Saved \(count) \(count == 1 ? "note" : "notes")")
        case .nothingToStore:
            self.init(notification: "Nothing to save: no notes were found in the recording")
        case .deferred(let message):
            self.init(
                sound: .failure,
                notification: "Recording kept, not processed yet: \(message). Run `voxmd retry` once it is fixed."
            )
        case .failure(let message):
            self.init(sound: .failure, notification: message)
        }
    }
}
