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
            hints: TranscriptionHints = TranscriptionHints(),
            silenceThresholdDB: Double? = nil
        ) {
            let ids = IDSequence()
            let clock = self.clock
            self.transcriber = transcriber
            self.organizer = organizer
            self.store = store
            self.journal = InMemoryJournal()
            self.pipeline = Pipeline(
                transcriber: transcriber, organizer: organizer, store: store, journal: journal,
                hints: hints, silenceThresholdDB: silenceThresholdDB, now: { clock.date }, makeID: { ids.next() }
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

    @Test func aSilentRecordingIsJournaledButNeverTranscribed() async throws {
        let rig = Rig(silenceThresholdDB: -60)
        let outcome = try await rig.pipeline.process(.silence())

        #expect(outcome == .nothingToStore)
        #expect(await rig.transcriber.calls == 0)
        #expect(await rig.organizer.calls == 0)
        let entry = try #require(await rig.journal.entry("ID1"))
        #expect(entry.stage == .done)
        #expect(entry.transcript?.text == "")
    }

    @Test func quietSpeechAboveTheThresholdIsStillTranscribed() async throws {
        let rig = Rig(silenceThresholdDB: -60)
        let whisper = AudioClip(samples: [0, 0.01, -0.02, 0])  // peak -34 dB
        #expect(try await rig.pipeline.process(whisper) == .stored(count: 2))
        #expect(await rig.transcriber.calls == 1)
    }

    @Test func withoutAThresholdEvenSilenceIsTranscribed() async throws {
        let rig = Rig()
        _ = try await rig.pipeline.process(.silence())
        #expect(await rig.transcriber.calls == 1)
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
        #expect(retried.outcomes == [.stored(count: 1)])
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
        #expect(retried.outcomes == [.stored(count: 2)])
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
        #expect(retried.outcomes == [.stored(count: 2)])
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
        #expect(outcomes.outcomes == [.stored(count: 1), .stored(count: 1)])
        #expect(await rig.store.calls.map(\.sourceID) == ["ID1", "ID2"])
        #expect(try await rig.pipeline.retryPending() == RetryReport())
    }

    @Test func retryCanBeLimitedToChosenEntries() async throws {
        let rig = Rig(organizer: ScriptedOrganizer([
            .failure(TestError("down")), .failure(TestError("down")),
            .success([.sample(.todo, "second")]),
        ]))
        _ = try await rig.pipeline.process(.silence())
        _ = try await rig.pipeline.process(.silence())

        let report = try await rig.pipeline.retryPending(only: ["ID2"])

        #expect(report.outcomes == [.stored(count: 1)])
        #expect(await rig.store.calls.map(\.sourceID) == ["ID2"])
        #expect(try #require(await rig.journal.entry("ID1")).stage == .transcribed)
        #expect(try await rig.pipeline.pendingEntries().map(\.id) == ["ID1"])
    }

    @Test func retryReportsEachEntryAsSoonAsItIsProcessed() async throws {
        let rig = Rig(organizer: ScriptedOrganizer([
            .failure(TestError("down")), .failure(TestError("down")),
            .success([.sample()]), .failure(TestError("still down")),
        ]))
        _ = try await rig.pipeline.process(.silence())
        rig.clock.advance(by: 60)
        _ = try await rig.pipeline.process(.silence())

        let seen = Collected<String>()
        _ = try await rig.pipeline.retryPending { id, outcome in
            seen.add("\(id): \(outcome)")
        }

        #expect(seen.values == ["ID1: stored(count: 1)", "ID2: deferred(entryID: \"ID2\", message: \"still down\")"])
    }

    @Test func retryLeavesAnEntryClaimedElsewhereAlone() async throws {
        let rig = Rig()
        // `begin` claims the entry, as another pipeline would while it works on it.
        let entry = try await rig.journal.begin(id: "other", clip: .silence(), createdAt: rig.clock.date)

        let report = try await rig.pipeline.retryPending()

        #expect(report == RetryReport(busy: ["other"]))
        #expect(await rig.transcriber.calls == 0)
        #expect(await rig.journal.entry("other") == entry)
        #expect(await rig.journal.claimed == ["other"])
    }

    @Test func retrySkipsAnEntryThatFinishedAfterItWasListed() async throws {
        let rig = Rig()
        _ = try await rig.pipeline.process(.silence())
        var stale = try #require(await rig.journal.entry("ID1"))
        stale.stage = .recorded
        await rig.journal.returnOnNextPending([stale])

        #expect(try await rig.pipeline.retryPending() == RetryReport())
        #expect(await rig.transcriber.calls == 1)
        #expect(await rig.store.calls.count == 1)
    }

    @Test func retryResumesFromThePersistedStageNotTheListedOne() async throws {
        let rig = Rig(organizer: ScriptedOrganizer([.failure(TestError("down")), .success([.sample()])]))
        _ = try await rig.pipeline.process(.silence())
        var stale = try #require(await rig.journal.entry("ID1"))
        stale.stage = .recorded
        stale.transcript = nil
        await rig.journal.returnOnNextPending([stale])

        let report = try await rig.pipeline.retryPending()

        #expect(report.outcomes == [.stored(count: 1)])
        #expect(await rig.transcriber.calls == 1)
    }

    @Test func claimIsReleasedWhenAStageFails() async throws {
        let rig = Rig(organizer: ScriptedOrganizer([.failure(TestError("down"))]))
        _ = try await rig.pipeline.process(.silence())
        #expect(await rig.journal.claimed.isEmpty)
    }

    @Test func claimIsReleasedWhenTheJournalThrows() async throws {
        let rig = Rig()
        await rig.journal.failNextSave(with: TestError("read-only"))
        await #expect(throws: TestError("read-only")) {
            _ = try await rig.pipeline.process(.silence())
        }
        #expect(await rig.journal.claimed.isEmpty)
    }
}
