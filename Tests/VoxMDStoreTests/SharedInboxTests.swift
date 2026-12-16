import Foundation
import Testing
import VoxMDCore
@testable import VoxMDStore

@Suite struct SharedInboxTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let clip = AudioClip(samples: [0, 0.25, -0.25, 0.5])

    private func inbox(_ dir: TempDirectory, _ machine: String) -> SharedInbox {
        SharedInbox(directory: dir.url.appendingPathComponent("inbox"), machine: machine)
    }

    private func journal(_ dir: TempDirectory, _ machine: String) -> FileJournal {
        FileJournal(directory: inbox(dir, machine).ownDirectory)
    }

    @Test func aSyncedCopyOfARecordingInProgressIsNotProcessedByTheOtherMachine() async throws {
        let diskA = try TempDirectory()
        let diskB = try TempDirectory()
        _ = try await journal(diskA, "a").begin(id: "A1", clip: clip, createdAt: t0)
        // What a sync service does: the files arrive on the other disk, the flock does not.
        try FileManager.default.copyItem(
            at: diskA.url.appendingPathComponent("inbox"), to: diskB.url.appendingPathComponent("inbox")
        )

        let onB = journal(diskB, "b")
        let pipeline = Pipeline(
            transcriber: UnexpectedWork(), organizer: UnexpectedWork(),
            store: MarkdownStore(layout: MarkdownLayout(root: diskB.url)), journal: onB
        )

        #expect(try await pipeline.retryPending() == RetryReport())
        #expect(try await inbox(diskB, "b").foreignPending().map(\.id) == ["A1"])
    }

    @Test func foreignMeansOtherMachinesAndUnownedEntries() async throws {
        let dir = try TempDirectory()
        _ = try await journal(dir, "a").begin(id: "from-a", clip: clip, createdAt: t0 + 20)
        _ = try await journal(dir, "b").begin(id: "from-b", clip: clip, createdAt: t0 + 10)
        _ = try await journal(dir, "me").begin(id: "mine", clip: clip, createdAt: t0)
        let unowned = FileJournal(directory: dir.url.appendingPathComponent("inbox"))
        _ = try await unowned.begin(id: "unowned", clip: clip, createdAt: t0)
        var done = try await journal(dir, "a").begin(id: "done", clip: clip, createdAt: t0)
        done.stage = .done
        try await journal(dir, "a").save(done)

        #expect(try await inbox(dir, "me").foreignPending().map(\.id) == ["unowned", "from-b", "from-a"])
    }

    @Test func aMissingInboxHasNoForeignEntries() async throws {
        let dir = try TempDirectory()
        #expect(try await inbox(dir, "me").foreignPending().isEmpty)
    }

    @Test func adoptingMovesTheEntryAtItsStageWithItsAudio() async throws {
        let dir = try TempDirectory()
        let theirs = journal(dir, "a")
        var entry = try await theirs.begin(id: "A1", clip: clip, createdAt: t0)
        entry.stage = .transcribed
        entry.transcript = Transcript(id: "A1", text: "hello", language: "en", createdAt: t0)
        try await theirs.save(entry)
        await theirs.release(id: "A1")

        #expect(try await inbox(dir, "me").adopt(id: "A1") == .adopted)

        let mine = journal(dir, "me")
        #expect(try await mine.claim(id: "A1") == .claimed(entry))
        #expect(try await mine.audio(for: entry).samples.count == 4)
        #expect(try await theirs.pending().isEmpty)
        #expect(!dir.exists("inbox/a/A1.wav"))
        #expect(!dir.exists("inbox/a/A1.lock"))
    }

    @Test func anUnownedEntryCanBeAdopted() async throws {
        let dir = try TempDirectory()
        let unowned = FileJournal(directory: dir.url.appendingPathComponent("inbox"))
        let entry = try await unowned.begin(id: "old", clip: clip, createdAt: t0)
        await unowned.release(id: "old")

        #expect(try await inbox(dir, "me").adopt(id: "old") == .adopted)
        #expect(try await journal(dir, "me").pending() == [entry])
    }

    @Test func anEntryLockedByALocalProcessIsNotAdopted() async throws {
        let dir = try TempDirectory()
        let holder = journal(dir, "a")
        _ = try await holder.begin(id: "A1", clip: clip, createdAt: t0)

        #expect(try await inbox(dir, "me").adopt(id: "A1") == .busy)
        #expect(dir.exists("inbox/a/A1.json"))
        #expect(dir.exists("inbox/a/A1.wav"))
    }

    @Test(arguments: ["unknown", "mine", "done", "../a/A1", ""])
    func onlyUnfinishedForeignEntriesCanBeAdopted(id: String) async throws {
        let dir = try TempDirectory()
        _ = try await journal(dir, "me").begin(id: "mine", clip: clip, createdAt: t0)
        let theirs = journal(dir, "a")
        _ = try await theirs.begin(id: "A1", clip: clip, createdAt: t0)
        var done = try await theirs.begin(id: "done", clip: clip, createdAt: t0)
        done.stage = .done
        try await theirs.save(done)

        #expect(try await inbox(dir, "me").adopt(id: id) == .notFound)
        #expect(dir.exists("inbox/a/A1.json"))
        #expect(dir.exists("inbox/a/done.json"))
    }

    @Test func anInterruptedAdoptionCanBeFinished() async throws {
        let dir = try TempDirectory()
        let theirs = journal(dir, "a")
        let entry = try await theirs.begin(id: "A1", clip: clip, createdAt: t0)
        await theirs.release(id: "A1")
        // As if the process died after moving the audio and before moving the JSON.
        let shared = inbox(dir, "me")
        try FileManager.default.createDirectory(at: shared.ownDirectory, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: dir.url.appendingPathComponent("inbox/a/A1.wav"),
            to: shared.ownDirectory.appendingPathComponent("A1.wav")
        )

        #expect(try await shared.adopt(id: "A1") == .adopted)
        #expect(try await journal(dir, "me").audio(for: entry).samples.count == 4)
    }

    @Test func machineIDIsAStableDirectoryName() {
        let id = MachineID.current()
        #expect(id == MachineID.current())
        #expect(id.count == 16)
        #expect(id.allSatisfy { $0.isHexDigit })
        #expect(MachineID.digest("one machine") != MachineID.digest("another machine"))
    }
}

private struct UnexpectedWork: Transcriber, Organizer {
    struct Called: Error {}

    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription {
        Issue.record("Transcribed a recording that belongs to another machine")
        throw Called()
    }

    func organize(_ transcript: Transcript) async throws -> [NoteItem] {
        Issue.record("Organised a recording that belongs to another machine")
        throw Called()
    }
}
