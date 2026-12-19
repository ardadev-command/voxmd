import Foundation
import Testing
@testable import VoxMDCore

actor FakeRecorder: AudioRecorder {
    private var startFailures: [TestError]
    private var clips: [AudioClip]
    private(set) var startCalls = 0
    private(set) var stopCalls = 0

    init(startFailures: [TestError] = [], clips: [AudioClip] = [.silence()]) {
        self.startFailures = startFailures
        self.clips = clips
    }

    func start() async throws {
        startCalls += 1
        if !startFailures.isEmpty { throw startFailures.removeFirst() }
    }

    func stop() async throws -> AudioClip {
        stopCalls += 1
        return clips.count > 1 ? clips.removeFirst() : clips[0]
    }
}

actor RecordingNotifier: Notifier {
    private(set) var events: [NotifierEvent] = []
    func notify(_ event: NotifierEvent) async { events.append(event) }
}

/// Blocks every transcription until `open()` is called.
actor GatedTranscriber: Transcriber {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
        return RawTranscription(text: "gated words")
    }
}

/// Polls until `condition` holds, failing the test after `timeout`.
func eventually(timeout: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

@Suite struct CoordinatorTests {
    private struct Rig {
        let recorder: FakeRecorder
        let notifier = RecordingNotifier()
        let store = RecordingStore()
        let transcriber: any Transcriber
        let scripted: ScriptedTranscriber
        let clock = ManualClock(0)
        let coordinator: Coordinator

        init(
            recorder: FakeRecorder = FakeRecorder(),
            transcriber: (any Transcriber)? = nil,
            settings: CoordinatorSettings = CoordinatorSettings(minimumHold: 0.3, maximumRecording: 120)
        ) {
            let scripted = ScriptedTranscriber(text: "water the plants")
            let transcriber = transcriber ?? scripted
            let ids = IDSequence()
            let clock = self.clock
            let pipeline = Pipeline(
                transcriber: transcriber,
                organizer: ScriptedOrganizer(items: [.sample()]),
                store: store,
                journal: InMemoryJournal(),
                makeID: { ids.next() }
            )
            self.recorder = recorder
            self.scripted = scripted
            self.transcriber = transcriber
            self.coordinator = Coordinator(
                recorder: recorder, pipeline: pipeline, notifier: notifier,
                settings: settings, now: { clock.seconds }
            )
        }

        func holdKey(for seconds: TimeInterval) async {
            await coordinator.handle(.pressed)
            clock.advance(by: seconds)
            await coordinator.handle(.released)
        }
    }

    /// A watcher only needs the latest state, so a slow one may miss intermediate values; each step waits for the
    /// state it expects instead of counting values.
    @Test func activityUpdatesFollowRecordingAndProcessing() async {
        let gate = GatedTranscriber()
        let rig = Rig(transcriber: gate)
        let seen = Collected<CoordinatorActivity>()
        let stream = await rig.coordinator.activityUpdates()
        let watcher = Task { for await activity in stream { seen.add(activity) } }

        #expect(await eventually { seen.values.last == CoordinatorActivity() })
        await rig.coordinator.handle(.pressed)
        #expect(await eventually { seen.values.last == CoordinatorActivity(isRecording: true, queued: 0) })
        rig.clock.advance(by: 1)
        await rig.coordinator.handle(.released)
        #expect(await eventually { seen.values.last == CoordinatorActivity(isRecording: false, queued: 1) })
        await gate.open()
        #expect(await eventually { seen.values.last == CoordinatorActivity() })
        watcher.cancel()
    }

    @Test func aNewWatcherStartsFromTheCurrentActivity() async {
        let rig = Rig()
        await rig.coordinator.handle(.pressed)
        var iterator = await rig.coordinator.activityUpdates().makeAsyncIterator()
        #expect(await iterator.next() == CoordinatorActivity(isRecording: true, queued: 0))
    }

    @Test func recordsAndProcessesAHeldKey() async {
        let rig = Rig()
        await rig.holdKey(for: 1)
        await rig.coordinator.waitUntilIdle()

        #expect(await rig.notifier.events == [.recordingStarted, .recordingStopped(queued: 1), .stored(count: 1)])
        #expect(await rig.store.calls.count == 1)
        #expect(await rig.coordinator.isRecording == false)
    }

    @Test func discardsAccidentalTaps() async {
        let rig = Rig()
        await rig.holdKey(for: 0.1)
        await rig.coordinator.waitUntilIdle()

        #expect(await rig.notifier.events == [.recordingStarted, .recordingDiscarded(reason: .tooShort)])
        #expect(await rig.recorder.stopCalls == 1)
        #expect(await rig.scripted.calls == 0)
    }

    @Test func discardsEmptyRecordings() async {
        let rig = Rig(recorder: FakeRecorder(clips: [AudioClip(samples: [])]))
        await rig.holdKey(for: 1)
        await rig.coordinator.waitUntilIdle()

        #expect(await rig.notifier.events == [.recordingStarted, .recordingDiscarded(reason: .empty)])
        #expect(await rig.scripted.calls == 0)
    }

    @Test func aRequestedStopKeepsEvenAShortRecording() async {
        let rig = Rig()
        #expect(await rig.coordinator.startRecording())
        rig.clock.advance(by: 0.05)  // far below the minimum hold of a key press
        #expect(await rig.coordinator.stopRecording())
        await rig.coordinator.waitUntilIdle()

        #expect(await rig.notifier.events == [.recordingStarted, .recordingStopped(queued: 1), .stored(count: 1)])
    }

    @Test func requestsToStartOrStopAtTheWrongTimeChangeNothing() async {
        let rig = Rig()
        #expect(await rig.coordinator.stopRecording() == false)
        #expect(await rig.recorder.stopCalls == 0)

        #expect(await rig.coordinator.startRecording())
        #expect(await rig.coordinator.startRecording() == false)
        #expect(await rig.recorder.startCalls == 1)
        _ = await rig.coordinator.stopRecording()
        await rig.coordinator.waitUntilIdle()
    }

    @Test func aRequestedStartThatFailsReportsIt() async {
        let rig = Rig(recorder: FakeRecorder(startFailures: [TestError("no microphone")]))
        #expect(await rig.coordinator.startRecording() == false)
        #expect(await rig.coordinator.isRecording == false)
        #expect(await rig.notifier.events.count == 1)
    }

    @Test func requestsAndKeyPressesShareOneRecording() async {
        let rig = Rig()
        #expect(await rig.coordinator.startRecording())
        await rig.coordinator.handle(.pressed)  // the hotkey while a socket recording runs: no second recording
        #expect(await rig.recorder.startCalls == 1)
        _ = await rig.coordinator.stopRecording()
        await rig.coordinator.waitUntilIdle()
    }

    @Test func ignoresRepeatedPressesAndStrayReleases() async {
        let rig = Rig()
        await rig.coordinator.handle(.released)
        #expect(await rig.recorder.stopCalls == 0)

        await rig.coordinator.handle(.pressed)
        await rig.coordinator.handle(.pressed)
        #expect(await rig.recorder.startCalls == 1)
        rig.clock.advance(by: 1)
        await rig.coordinator.handle(.released)
        await rig.coordinator.waitUntilIdle()
        #expect(await rig.recorder.stopCalls == 1)
    }

    @Test func stopsAutomaticallyAtTheMaximumLength() async {
        let rig = Rig(settings: CoordinatorSettings(minimumHold: 0.3, maximumRecording: 0.05))
        await rig.coordinator.handle(.pressed)

        let finished = await eventually { await rig.notifier.events.contains(.stored(count: 1)) }
        #expect(finished)
        #expect(await rig.coordinator.isRecording == false)

        await rig.coordinator.handle(.released)   // late release is ignored
        #expect(await rig.recorder.stopCalls == 1)
    }

    @Test func reportsStartFailureAndRecoversOnTheNextPress() async {
        let rig = Rig(recorder: FakeRecorder(startFailures: [TestError("no microphone")]))
        await rig.coordinator.handle(.pressed)
        #expect(await rig.coordinator.isRecording == false)
        #expect(await rig.notifier.events == [.failure(message: "Could not start recording: no microphone")])

        await rig.holdKey(for: 1)
        await rig.coordinator.waitUntilIdle()
        #expect(await rig.store.calls.count == 1)
    }

    @Test func queuesRecordingsWhileEarlierOnesAreStillProcessing() async {
        let gate = GatedTranscriber()
        let rig = Rig(transcriber: gate)

        await rig.holdKey(for: 1)
        await rig.holdKey(for: 1)
        #expect(await rig.notifier.events == [
            .recordingStarted, .recordingStopped(queued: 1),
            .recordingStarted, .recordingStopped(queued: 2),
        ])
        #expect(await rig.store.calls.isEmpty)

        await gate.open()
        await rig.coordinator.waitUntilIdle()
        #expect(await rig.store.calls.map(\.sourceID) == ["ID1", "ID2"])
    }

    @Test func shutdownKeepsARecordingInProgress() async {
        let rig = Rig()
        await rig.coordinator.handle(.pressed)
        await rig.coordinator.shutdown()

        #expect(await rig.store.calls.count == 1)
        #expect(await rig.coordinator.isRecording == false)
    }

    @Test func runConsumesAnEventStream() async {
        let rig = Rig()
        let (stream, continuation) = AsyncStream.makeStream(of: HotkeyEvent.self)
        let loop = Task { await rig.coordinator.run(stream) }

        continuation.yield(.pressed)
        let started = await eventually { await rig.recorder.startCalls == 1 }
        #expect(started)
        rig.clock.advance(by: 1)
        continuation.yield(.released)
        continuation.finish()
        await loop.value
        await rig.coordinator.waitUntilIdle()

        #expect(await rig.store.calls.count == 1)
    }
}
