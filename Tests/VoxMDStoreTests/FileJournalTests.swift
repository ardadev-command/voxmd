import Foundation
import Testing
import VoxMDCore
@testable import VoxMDStore

@Suite struct FileJournalTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func clip() -> AudioClip { AudioClip(samples: [0, 0.25, -0.25, 0.5]) }

    @Test func beginPersistsAudioAndEntry() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)
        let entry = try await journal.begin(id: "A", clip: clip(), createdAt: t0)

        #expect(entry.stage == .recorded)
        #expect(dir.exists("A.json"))
        #expect(dir.exists("A.wav"))
        let restored = try await journal.audio(for: entry)
        #expect(restored.samples.count == 4)
        #expect(abs(restored.samples[1] - 0.25) < 0.001)
    }

    @Test func survivesARestart() async throws {
        let dir = try TempDirectory()
        var entry = try await FileJournal(directory: dir.url).begin(id: "A", clip: clip(), createdAt: t0)
        entry.stage = .organized
        entry.attempts = 2
        entry.lastError = "disk full"
        entry.transcript = Transcript(id: "A", text: "hello", language: "en", createdAt: t0)
        entry.items = [.sample(.idea, "Idea")]
        try await FileJournal(directory: dir.url).save(entry)

        let pending = try await FileJournal(directory: dir.url).pending()
        #expect(pending == [entry])
    }

    @Test func pendingExcludesFinishedEntriesAndIsOldestFirst() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)
        _ = try await journal.begin(id: "late", clip: clip(), createdAt: t0 + 60)
        _ = try await journal.begin(id: "early", clip: clip(), createdAt: t0)
        var done = try await journal.begin(id: "done", clip: clip(), createdAt: t0 + 30)
        done.stage = .done
        try await journal.save(done)

        #expect(try await journal.pending().map(\.id) == ["early", "late"])
    }

    @Test func skipsCorruptEntriesInsteadOfFailing() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)
        _ = try await journal.begin(id: "good", clip: clip(), createdAt: t0)
        try "{ not json".write(to: dir.url.appendingPathComponent("bad.json"), atomically: true, encoding: .utf8)

        #expect(try await journal.pending().map(\.id) == ["good"])
    }

    @Test func emptyOrMissingDirectoryHasNothingPending() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url.appendingPathComponent("does-not-exist"))
        #expect(try await journal.pending().isEmpty)
    }

    @Test func pruneRemovesOnlyOldAudioOfFinishedEntries() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)

        var oldDone = try await journal.begin(id: "old-done", clip: clip(), createdAt: t0)
        oldDone.stage = .done
        try await journal.save(oldDone)
        _ = try await journal.begin(id: "old-pending", clip: clip(), createdAt: t0)
        var freshDone = try await journal.begin(id: "fresh-done", clip: clip(), createdAt: t0 + 10_000)
        freshDone.stage = .done
        try await journal.save(freshDone)

        let removed = try await journal.pruneAudio(createdBefore: t0 + 5_000)

        #expect(removed == 1)
        #expect(!dir.exists("old-done.wav"))
        #expect(dir.exists("old-done.json"))
        #expect(dir.exists("old-pending.wav"))
        #expect(dir.exists("fresh-done.wav"))
    }
}
