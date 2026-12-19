import Testing
@testable import VoxMDPlatform

@Suite struct LinuxNotifierTests {
    @Test func everySoundHasAFreedesktopName() {
        let names = [FeedbackPlan.Sound.start, .stop, .success, .failure].map(LinuxNotifier.soundName)
        #expect(names == ["message-new-instant", "message", "complete", "dialog-error"])
    }

    @Test func notificationTextIsNeverReadAsAnOption() {
        let arguments = LinuxNotifier.notificationArguments("--urgency=critical")
        let separator = arguments.firstIndex(of: "--")
        #expect(separator != nil)
        #expect(arguments.last == "--urgency=critical")
        #expect(arguments.firstIndex(of: "--urgency=critical")! > separator!)
    }
}
