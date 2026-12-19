import Testing
import VoxMDCore
@testable import VoxMDPlatform

@Suite struct FeedbackPlanTests {
    @Test func recordingGetsSoundsButNoNotification() {
        #expect(FeedbackPlan(for: .recordingStarted) == .init(sound: .start))
        #expect(FeedbackPlan(for: .recordingStopped(queued: 1)) == .init(sound: .stop))
    }

    @Test func anAccidentalTapIsSilent() {
        #expect(FeedbackPlan(for: .recordingDiscarded(reason: .tooShort)) == .init())
    }

    @Test func anEmptyRecordingExplainsItself() {
        let plan = FeedbackPlan(for: .recordingDiscarded(reason: .empty))
        #expect(plan.sound == .failure)
        #expect(plan.notification?.contains("microphone") == true)
    }

    @Test func storedNotesAreCountedWithTheRightPlural() {
        #expect(FeedbackPlan(for: .stored(count: 1)).notification == "Saved 1 note")
        #expect(FeedbackPlan(for: .stored(count: 3)).notification == "Saved 3 notes")
    }

    @Test func aDeferredRecordingSaysItIsSafeAndHowToRetry() {
        let plan = FeedbackPlan(for: .deferred(message: "LLM unreachable"))
        #expect(plan.sound == .failure)
        #expect(plan.notification?.contains("LLM unreachable") == true)
        #expect(plan.notification?.contains("voxmd retry") == true)
    }
}
