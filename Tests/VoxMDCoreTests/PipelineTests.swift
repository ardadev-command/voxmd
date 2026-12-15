import Foundation
import Testing
@testable import VoxMDCore

@Suite struct PipelineTests {
    private struct Rig {
        let transcriber: ScriptedTranscriber
        let organizer: ScriptedOrganizer
        let store: RecordingStore
        let journal: InMemoryJournal
        let pipeline: Pipeline
        let clock = ManualClock()

        init(
            transcriber: ScriptedTranscriber = ScriptedTranscriber(text: "buy milk and refactor the parser"),
            organizer: ScriptedOrganizer = ScriptedOrganizer(items: [.sample(.todo, "Buy milk"), .sample(.techNote, "Parser")]),
            store: RecordingStore = RecordingStore(),
            hints: TranscriptionHints = TranscriptionHints()
        ) {
            let ids = IDSequence()
            let clock = self.clock
            self.transcriber = transcriber
            self.organizer = organizer
            self.store = store
            self.journal = InMemoryJournal()
            self.pipeline = Pipeline(
                transcriber: transcriber, organizer: organizer, store: store, journal: journal,
                hints: hints, now: { clock.date }, makeID: { ids.next() }
            )
        }
    }

    @Test func storesOrganisedItemsAndFinishesTheEntry() async throws {
        let rig = Rig()
        let outcome = try await rig.pipeline.process(.silence())

        #expect(outcome == .stored(count: 2))
        let calls = await rig.store.calls
        #expect(calls.count == 1)
        #expect(calls[0].sourceID == "ID1")
        #expect(calls[0].items.map(\.title) == ["Buy milk", "Parser"])

        let entry = try #require(await rig.journal.entry("ID1"))
        #expect(entry.stage == .done)
        #expect(entry.transcript?.text == "buy milk and refactor the parser")
        #expect(entry.attempts == 0)
    }

    @Test func passesHintsToTheTranscriber() async throws {
        let hints = TranscriptionHints(language: "tr", initialPrompt: "Swift")
        let rig = Rig(hints: hints)
        _ = try await rig.pipeline.process(.silence())
        #expect(await rig.transcriber.lastHints == hints)
    }

    @Test func blankTranscriptSkipsOrganiserAndStore() async throws {
        let rig = Rig(transcriber: ScriptedTranscriber(text: "  \n "))
        let outcome = try await rig.pipeline.process(.silence())

        #expect(outcome == .nothingToStore)
        #expect(await rig.organizer.calls == 0)
        #expect(await rig.store.calls.isEmpty)
        #expect(try #require(await rig.journal.entry("ID1")).stage == .done)
    }

    @Test func emptyOrganiserResultSkipsTheStore() async throws {
        let rig = Rig(organizer: ScriptedOrganizer(items: []))
        let outcome = try await rig.pipeline.process(.silence())

        #expect(outcome == .nothingToStore)
        #expect(await rig.store.calls.isEmpty)
        #expect(try #require(await rig.journal.entry("ID1")).stage == .done)
    }

    @Test func organiserFailureDefersAndRetryDoesNotTranscribeAgain() async throws {
        let rig = Rig(organizer: ScriptedOrganizer([
            .failure(TestError("llm down")),
            .success([.sample()]),
        ]))

        let first = try await rig.pipeline.process(.silence())
        #expect(first == .deferred(entryID: "ID1", message: "llm down"))
        let stalled = try #require(await rig.journal.entry("ID1"))
        #expect(stalled.stage == .transcribed)
        #expect(stalled.attempts == 1)
        #expect(stalled.lastError == "llm down")
        #expect(await rig.store.calls.isEmpty)

        let retried = try await rig.pipeline.retryPending()
        #expect(retried == [.stored(count: 1)])
        #expect(await rig.transcriber.calls == 1)
        let finished = try #require(await rig.journal.entry("ID1"))
        #expect(finished.stage == .done)
        #expect(finished.lastError == nil)
    }

    @Test func transcriberFailureKeepsTheRecordingForRetry() async throws {
        let transcriber = ScriptedTranscriber([
            .failure(TestError("model missing")),
            .success(RawTranscription(text: "call the dentist")),
        ])
        let rig = Rig(transcriber: transcriber)

        let first = try await rig.pipeline.process(.silence())
        #expect(first == .deferred(entryID: "ID1", message: "model missing"))
        #expect(try #require(await rig.journal.entry("ID1")).stage == .recorded)

        let retried = try await rig.pipeline.retryPending()
        #expect(retried == [.stored(count: 2)])
        #expect(await rig.transcriber.calls == 2)
    }

    @Test func storeFailureKeepsItemsAndRetryDoesNotCallTheLLMAgain() async throws {
        let rig = Rig(store: RecordingStore(failures: [TestError("disk full")]))

        let first = try await rig.pipeline.process(.silence())
        #expect(first == .deferred(entryID: "ID1", message: "disk full"))
        let stalled = try #require(await rig.journal.entry("ID1"))
        #expect(stalled.stage == .organized)
        #expect(stalled.items?.count == 2)

        let retried = try await rig.pipeline.retryPending()
        #expect(retried == [.stored(count: 2)])
        #expect(await rig.organizer.calls == 1)
        #expect(await rig.store.calls.count == 1)
    }

    @Test func retryProcessesOldestFirstAndSkipsFinishedEntries() async throws {
        let rig = Rig(organizer: ScriptedOrganizer([
            .failure(TestError("down")),      // ID1 fails
            .failure(TestError("down")),      // ID2 fails
            .success([.sample(.todo, "first")]),
            .success([.sample(.todo, "second")]),
        ]))
        _ = try await rig.pipeline.process(.silence())
        rig.clock.advance(by: 60)
        _ = try await rig.pipeline.process(.silence())

        let outcomes = try await rig.pipeline.retryPending()
        #expect(outcomes == [.stored(count: 1), .stored(count: 1)])
        #expect(await rig.store.calls.map(\.sourceID) == ["ID1", "ID2"])
        #expect(try await rig.pipeline.retryPending().isEmpty)
    }
}
