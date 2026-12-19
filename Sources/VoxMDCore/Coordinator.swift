import Foundation

public struct CoordinatorSettings: Sendable, Equatable {
    /// Presses shorter than this are treated as accidental and discarded.
    public var minimumHold: TimeInterval
    /// Recordings are stopped automatically after this long.
    public var maximumRecording: TimeInterval

    public init(minimumHold: TimeInterval = 0.3, maximumRecording: TimeInterval = 120) {
        self.minimumHold = minimumHold
        self.maximumRecording = maximumRecording
    }
}

/// What the coordinator is busy with, for a status display.
public struct CoordinatorActivity: Sendable, Equatable {
    public var isRecording: Bool
    /// Recordings that were stopped and have not finished processing yet.
    public var queued: Int

    public init(isRecording: Bool = false, queued: Int = 0) {
        self.isRecording = isRecording
        self.queued = queued
    }

    public var isIdle: Bool { !isRecording && queued == 0 }
}

/// Turns hotkey events into recordings and feeds them to the pipeline.
///
/// States: `idle → recording → idle`. Finished recordings are handed to a serial worker, so a new
/// recording can start while earlier ones are still being transcribed; they are processed in order.
///
/// `handle(_:)` is meant to be called sequentially (one `for await` loop); `run(_:)` does that.
public actor Coordinator {
    private let recorder: any AudioRecorder
    private let notifier: any Notifier
    private let settings: CoordinatorSettings
    private let now: @Sendable () -> TimeInterval
    private let queue: AsyncStream<AudioClip>.Continuation

    private var recording = false { didSet { publishActivity() } }
    private var recordingStartedAt: TimeInterval = 0
    private var recordingGeneration = 0
    private var timeoutTask: Task<Void, Never>?
    private var queued = 0 { didSet { publishActivity() } }
    private var watchers: [UUID: AsyncStream<CoordinatorActivity>.Continuation] = [:]
    private var lastPublished = CoordinatorActivity()
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameter now: monotonic seconds; injectable so tests control the hold duration.
    public init(
        recorder: any AudioRecorder,
        pipeline: Pipeline,
        notifier: any Notifier,
        settings: CoordinatorSettings = CoordinatorSettings(),
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.recorder = recorder
        self.notifier = notifier
        self.settings = settings
        self.now = now

        let (stream, continuation) = AsyncStream.makeStream(of: AudioClip.self)
        self.queue = continuation

        Task { [self] in
            for await clip in stream {
                let event: NotifierEvent
                do {
                    switch try await pipeline.process(clip) {
                    case .stored(let count): event = .stored(count: count)
                    case .nothingToStore: event = .nothingToStore
                    case .deferred(_, let message): event = .deferred(message: message)
                    }
                } catch {
                    event = .failure(message: "Could not write the journal: \(error)")
                }
                await notifier.notify(event)
                await self.itemFinished()
            }
        }
    }

    public var isRecording: Bool { recording }

    /// The current activity, then one value for every change, until the consumer stops iterating.
    public func activityUpdates() -> AsyncStream<CoordinatorActivity> {
        let (stream, continuation) = AsyncStream.makeStream(of: CoordinatorActivity.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        watchers[id] = continuation
        continuation.yield(lastPublished)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeWatcher(id) }
        }
        return stream
    }

    private func removeWatcher(_ id: UUID) {
        watchers[id] = nil
    }

    private func publishActivity() {
        let activity = CoordinatorActivity(isRecording: recording, queued: queued)
        guard activity != lastPublished else { return }
        lastPublished = activity
        for watcher in watchers.values { watcher.yield(activity) }
    }

    /// Consumes hotkey events until the stream ends.
    public func run(_ events: AsyncStream<HotkeyEvent>) async {
        for await event in events { await handle(event) }
    }

    public func handle(_ event: HotkeyEvent) async {
        switch event {
        case .pressed: await beginRecording()
        case .released: await endRecording(enforceMinimum: true)
        }
    }

    /// Starts a recording on request instead of a key press. Returns false when one is already running or it
    /// could not be started.
    public func startRecording() async -> Bool {
        guard !recording else { return false }
        await beginRecording()
        return recording
    }

    /// Ends the recording on request. Unlike a key release this never discards a short recording: the user
    /// asked for exactly this one. Returns false when nothing was recording.
    public func stopRecording() async -> Bool {
        guard recording else { return false }
        await endRecording(enforceMinimum: false)
        return true
    }

    /// Suspends until nothing is recording and every queued clip has been processed.
    public func waitUntilIdle() async {
        guard recording || queued > 0 else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    /// Finishes a recording in progress (its audio is kept), drains the queue and stops the worker.
    public func shutdown() async {
        if recording { await endRecording(enforceMinimum: false) }
        queue.finish()
        await waitUntilIdle()
    }

    // MARK: - Recording

    private func beginRecording() async {
        guard !recording else { return }
        recording = true
        recordingStartedAt = now()
        recordingGeneration += 1
        let generation = recordingGeneration

        do {
            try await recorder.start()
        } catch {
            recording = false
            await notifier.notify(.failure(message: "Could not start recording: \(error)"))
            resumeWaitersIfIdle()
            return
        }

        timeoutTask = Task { [weak self, limit = settings.maximumRecording] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            await self?.timedOut(generation: generation)
        }
        await notifier.notify(.recordingStarted)
    }

    private func timedOut(generation: Int) async {
        guard recording, generation == recordingGeneration else { return }
        await endRecording(enforceMinimum: false)
    }

    private func endRecording(enforceMinimum: Bool) async {
        guard recording else { return }
        recording = false
        timeoutTask?.cancel()
        timeoutTask = nil
        let held = now() - recordingStartedAt

        let clip: AudioClip
        do {
            clip = try await recorder.stop()
        } catch {
            await notifier.notify(.failure(message: "Could not stop recording: \(error)"))
            resumeWaitersIfIdle()
            return
        }

        if enforceMinimum && held < settings.minimumHold {
            await notifier.notify(.recordingDiscarded(reason: .tooShort))
        } else if clip.isEmpty {
            await notifier.notify(.recordingDiscarded(reason: .empty))
        } else {
            queued += 1
            queue.yield(clip)
            await notifier.notify(.recordingStopped(queued: queued))
        }
        resumeWaitersIfIdle()
    }

    private func itemFinished() {
        queued -= 1
        resumeWaitersIfIdle()
    }

    private func resumeWaitersIfIdle() {
        guard !recording, queued == 0 else { return }
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }
}
