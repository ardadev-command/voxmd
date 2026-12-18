import Foundation
import Testing
import VoxMDCore
@testable import VoxMDStore

/// Two disks stand in for two machines that share a notes folder through a sync service. A sync service
/// cannot merge a file that was changed on both sides, so a file name that exists on both disks with
/// different content is a conflict.
@Suite struct SyncedFolderTests {
    private static let morning = Date(timeIntervalSince1970: 1_797_330_600)  // 2026-12-15 10:30 UTC
    private static let utc = TimeZone(identifier: "UTC")!

    private func store(
        _ disk: TempDirectory, machineName: String? = nil, machineID: String = "id-1"
    ) -> MarkdownStore {
        MarkdownStore(
            layout: MarkdownLayout(root: disk.url, machineName: machineName),
            timeZone: Self.utc, machineID: machineID
        )
    }

    private func transcript(_ id: String) -> Transcript {
        Transcript(id: id, text: "irrelevant", createdAt: Self.morning)
    }

    private func markdownFiles(_ disk: TempDirectory) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: disk.url.path).filter { $0.hasSuffix(".md") }.sorted()
    }

    private func conflicts(_ a: TempDirectory, _ b: TempDirectory) throws -> [String] {
        try Set(markdownFiles(a)).intersection(markdownFiles(b)).sorted().filter {
            try a.read($0) != b.read($0)
        }
    }

    @Test func aSharedFileIsAConflictWhenBothMachinesWriteIt() async throws {
        let a = try TempDirectory()
        let b = try TempDirectory()
        try await store(a).append([.sample(.todo, "From A")], source: transcript("TA"))
        try await store(b).append([.sample(.todo, "From B")], source: transcript("TB"))

        #expect(try conflicts(a, b) == ["todos.md"])
    }

    @Test func machineSpecificFilesNeverConflict() async throws {
        let a = try TempDirectory()
        let b = try TempDirectory()
        let items: [NoteItem] = [.sample(.todo, "Task"), .sample(.idea, "Idea"), .sample(.techNote, "Note")]
        try await store(a, machineName: "mac", machineID: "id-a").append(items, source: transcript("TA"))
        try await store(b, machineName: "linux", machineID: "id-b").append(items, source: transcript("TB"))

        #expect(try conflicts(a, b).isEmpty)
        #expect(try markdownFiles(a) == ["project-ideas.mac.md", "tech-notes.mac.md", "todos.mac.md"])
        #expect(try markdownFiles(b) == ["project-ideas.linux.md", "tech-notes.linux.md", "todos.linux.md"])
        #expect(try a.read("todos.mac.md") == """
        # To-dos

        ## 2026-12-15
        - [ ] Task body  <!-- vx:TA.0 10:30 -->

        """)
    }

    @Test func fileNamesWithoutAnExtensionGetTheMachineAtTheEnd() {
        #expect(MarkdownLayout.fileName("todos.md", machine: "mac") == "todos.mac.md")
        #expect(MarkdownLayout.fileName("notes", machine: "mac") == "notes.mac")
        #expect(MarkdownLayout.fileName("my.notes.md", machine: "mac") == "my.notes.mac.md")
    }

    @Test func anEntryAnotherMachineAlreadyWroteIsNotWrittenAgain() async throws {
        // Machine A died after writing the note and before finishing its journal entry; B adopted it.
        let disk = try TempDirectory()
        try await store(disk, machineName: "linux", machineID: "id-b")
            .append([.sample(.todo, "Task")], source: transcript("T1"))

        try await store(disk, machineName: "mac", machineID: "id-a")
            .append([.sample(.todo, "Task")], source: transcript("T1"))

        #expect(try markdownFiles(disk) == ["todos.linux.md"])
    }

    @Test func aPreExistingSharedFileCountsAndIsLeftUntouched() async throws {
        let disk = try TempDirectory()
        try await store(disk).append([.sample(.todo, "Old")], source: transcript("OLD"))
        let before = try disk.read("todos.md")

        let split = store(disk, machineName: "mac")
        try await split.append([.sample(.todo, "Old")], source: transcript("OLD"))  // a retry: no duplicate
        try await split.append([.sample(.todo, "New")], source: transcript("NEW"))

        #expect(try disk.read("todos.md") == before)
        #expect(try disk.read("todos.mac.md").contains("vx:NEW.0"))
        #expect(try !disk.read("todos.mac.md").contains("vx:OLD.0"))
    }

    @Test func aMachineNameUsedByAnotherMachineIsRefused() async throws {
        let disk = try TempDirectory()
        try await store(disk, machineName: "mac", machineID: "id-a")
            .append([.sample(.todo, "First")], source: transcript("T1"))

        // Same config copied to a second machine.
        let imposter = store(disk, machineName: "mac", machineID: "id-b")
        await #expect(throws: StoreError.machineNameTaken(name: "mac", claimFile: ".voxmd/machine-names/mac")) {
            try await imposter.append([.sample(.todo, "Second")], source: transcript("T2"))
        }
        #expect(try !disk.read("todos.mac.md").contains("vx:T2.0"))

        // The rightful owner keeps writing.
        try await store(disk, machineName: "mac", machineID: "id-a")
            .append([.sample(.todo, "Third")], source: transcript("T3"))
        #expect(try disk.read("todos.mac.md").contains("vx:T3.0"))
    }

    @Test func sharedModeNeedsNoNameClaim() async throws {
        let disk = try TempDirectory()
        try await store(disk).append([.sample(.todo, "Task")], source: transcript("T1"))
        #expect(!disk.exists(".voxmd/machine-names"))
    }
}
