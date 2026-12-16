import Foundation
import Testing
import VoxMDCore
@testable import VoxMDStore

/// Two pipelines, each with its own `FileJournal` on the same directory, stand in for two voxmd processes:
/// `flock` locks belong to the open file description, so they exclude each other the same way.
@Suite struct ConcurrentProcessingTests {
    @Test func retrySkipsAnEntryThatAnotherPipelineIsProcessing() async throws {
        let dir = try TempDirectory()
        let gate = Gate()
        let liveOrganizer = CountingOrganizer(gate: gate)
        let retryOrganizer = CountingOrganizer()
        let live = pipeline(dir, liveOrganizer)
        let retry = pipeline(dir, retryOrganizer)

        let processing = Task { try await live.process(AudioClip(samples: [0, 0.25])) }
        await gate.waitUntilEntered()

        _ = try await retry.retryPending()
        let callsWhileBusy = await retryOrganizer.calls
        await gate.open()

        #expect(callsWhileBusy == 0)
        #expect(try await processing.value == .stored(count: 1))
        #expect(await liveOrganizer.calls == 1)
    }

    private func pipeline(_ dir: TempDirectory, _ organizer: CountingOrganizer) -> Pipeline {
        Pipeline(
            transcriber: FixedTranscriber(),
            organizer: organizer,
            store: MarkdownStore(layout: MarkdownLayout(root: dir.url)),
            journal: FileJournal(directory: dir.url.appendingPathComponent("inbox"))
        )
    }
}

private struct FixedTranscriber: Transcriber {
    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        RawTranscription(text: "buy milk")
    }
}

private actor CountingOrganizer: Organizer {
    private let gate: Gate?
    private(set) var calls = 0

    init(gate: Gate? = nil) { self.gate = gate }

    func organize(_ transcript: Transcript) async throws -> [NoteItem] {
        calls += 1
        await gate?.enter()
        return [.sample(.todo, "Buy milk")]
    }
}

/// Parks the caller of `enter()` until `open()` is called.
private actor Gate {
    private var entered = false
    private var parked: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        entered = true
        observers.forEach { $0.resume() }
        observers = []
        await withCheckedContinuation { parked = $0 }
    }

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { observers.append($0) }
    }

    func open() {
        parked?.resume()
        parked = nil
    }
}
