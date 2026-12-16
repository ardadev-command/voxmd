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

    @Test func aNewEntryIsClaimedUntilItIsReleased() async throws {
        let dir = try TempDirectory()
        let owner = FileJournal(directory: dir.url)
        let other = FileJournal(directory: dir.url)
        let entry = try await owner.begin(id: "A", clip: clip(), createdAt: t0)

        #expect(try await other.claim(id: "A") == .busy)
        #expect(try await owner.claim(id: "A") == .busy)
        await other.release(id: "A")  // not the holder: must change nothing
        #expect(try await other.claim(id: "A") == .busy)

        await owner.release(id: "A")
        #expect(try await other.claim(id: "A") == .claimed(entry))
        #expect(try await owner.claim(id: "A") == .busy)
    }

    @Test func claimReturnsWhatThePreviousHolderSaved() async throws {
        let dir = try TempDirectory()
        let owner = FileJournal(directory: dir.url)
        var entry = try await owner.begin(id: "A", clip: clip(), createdAt: t0)
        entry.stage = .transcribed
        entry.transcript = Transcript(id: "A", text: "hello", language: "en", createdAt: t0)
        try await owner.save(entry)
        await owner.release(id: "A")

        #expect(try await FileJournal(directory: dir.url).claim(id: "A") == .claimed(entry))
    }

    @Test func finishedAndMissingEntriesCannotBeClaimed() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)
        var entry = try await journal.begin(id: "A", clip: clip(), createdAt: t0)
        entry.stage = .done
        try await journal.save(entry)
        await journal.release(id: "A")

        #expect(try await journal.claim(id: "A") == .notPending)
        #expect(try await journal.claim(id: "missing") == .notPending)
        #expect(!dir.exists("A.lock"))
        #expect(!dir.exists("missing.lock"))
    }

    @Test func lockFileStaysWhileTheEntryIsPending() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)
        _ = try await journal.begin(id: "A", clip: clip(), createdAt: t0)
        await journal.release(id: "A")

        #expect(dir.exists("A.lock"))
    }

    @Test func aLeftoverLockFileDoesNotBlockAClaim() async throws {
        let dir = try TempDirectory()
        let journal = FileJournal(directory: dir.url)
        let entry = JournalEntry(id: "A", createdAt: t0, audioDuration: 1)
        try await journal.save(entry)
        try Data().write(to: dir.url.appendingPathComponent("A.lock"))

        #expect(try await journal.claim(id: "A") == .claimed(entry))
    }

    @Test func onlyOneOfManySimultaneousClaimantsWins() async throws {
        let dir = try TempDirectory()
        let owner = FileJournal(directory: dir.url)
        _ = try await owner.begin(id: "A", clip: clip(), createdAt: t0)
        await owner.release(id: "A")

        let journals = (0..<32).map { _ in FileJournal(directory: dir.url) }
        let winners = try await withThrowingTaskGroup(of: Bool.self) { group in
            for journal in journals {
                group.addTask {
                    if case .claimed = try await journal.claim(id: "A") { true } else { false }
                }
            }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(winners == 1)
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
