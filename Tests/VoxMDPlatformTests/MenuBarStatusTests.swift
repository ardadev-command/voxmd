import Foundation
import Testing
import VoxMDCore
@testable import VoxMDPlatform

@Suite struct MenuBarStatusTests {
    @Test func idleIsReady() {
        let status = MenuBarStatus(CoordinatorActivity())
        #expect(status.icon == .idle)
        #expect(status.title == "Ready")
        #expect(status.toggleTitle == "Start Recording")
    }

    @Test func recordingWinsOverQueuedWork() {
        let status = MenuBarStatus(CoordinatorActivity(isRecording: true, queued: 2))
        #expect(status.icon == .recording)
        #expect(status.title == "Recording…")
        #expect(status.toggleTitle == "Stop Recording")
    }

    @Test func queuedRecordingsAreCounted() {
        #expect(MenuBarStatus(CoordinatorActivity(queued: 1)).title == "Filing 1 recording…")
        #expect(MenuBarStatus(CoordinatorActivity(queued: 3)).title == "Filing 3 recordings…")
        #expect(MenuBarStatus(CoordinatorActivity(queued: 3)).icon == .processing)
    }

    @Test func theLastResultIsOneShortLine() {
        #expect(MenuBarStatus.lastResultLine("Saved 2 notes") == "Last: Saved 2 notes")
        let long = MenuBarStatus.lastResultLine("a\nb " + String(repeating: "x", count: 200), limit: 20)
        #expect(!long.contains("\n"))
        #expect(long.hasSuffix("…"))
        #expect(long.count == "Last: ".count + 20)
    }
}

@Suite struct ObservingNotifierTests {
    private actor Base: Notifier {
        private(set) var events: [NotifierEvent] = []
        func notify(_ event: NotifierEvent) async { events.append(event) }
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [NotifierEvent] = []
        func add(_ event: NotifierEvent) { lock.withLock { items.append(event) } }
        var values: [NotifierEvent] { lock.withLock { items } }
    }

    @Test func passesEventsOnAndReportsThem() async {
        let base = Base()
        let seen = Seen()
        let notifier = ObservingNotifier(base) { seen.add($0) }

        await notifier.notify(.recordingStarted)
        await notifier.notify(.stored(count: 2))

        #expect(await base.events == [.recordingStarted, .stored(count: 2)])
        #expect(seen.values == [.recordingStarted, .stored(count: 2)])
    }
}
