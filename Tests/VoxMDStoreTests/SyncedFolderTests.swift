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
        _ disk: TempDirectory, machineName: String? = nil, machineID: String = "id-1", clock: Date = morning
    ) -> MarkdownStore {
        MarkdownStore(
            layout: MarkdownLayout(root: disk.url, machineName: machineName),
            timeZone: Self.utc, machineID: machineID, now: { clock }
        )
    }

    /// Delivers the claim files of `from` to `to`, as a sync service would. Files have different names on
    /// every machine, so this never overwrites anything.
    private func sync(claimsOf from: TempDirectory, to: TempDirectory) throws {
        let files = FileManager.default
        let source = from.url.appendingPathComponent(".voxmd/claims", isDirectory: true)
        guard let enumerator = files.enumerator(atPath: source.path) else { return }
        for case let relative as String in enumerator where relative.hasSuffix(".json") {
            let target = to.url.appendingPathComponent(".voxmd/claims/\(relative)")
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? files.removeItem(at: target)
            try files.copyItem(at: source.appendingPathComponent(relative), to: target)
        }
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
        await #expect(throws: StoreError.machineNameTaken(name: "mac", claimFile: ".voxmd/claims/mac/id-a.json")) {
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
        #expect(!disk.exists(".voxmd/claims"))
    }

    // MARK: - Two machines claim the same name before the sync service has delivered anything

    @Test func whenBothClaimBeforeTheSyncTheEarlierClaimKeepsTheName() async throws {
        let a = try TempDirectory()
        let b = try TempDirectory()
        let early = Self.morning
        let late = Self.morning.addingTimeInterval(5)
        // Neither disk has seen the other's claim, so both writes are accepted.
        try await store(a, machineName: "mac", machineID: "id-a", clock: early)
            .append([.sample(.todo, "A")], source: transcript("TA"))
        try await store(b, machineName: "mac", machineID: "id-b", clock: late)
            .append([.sample(.todo, "B")], source: transcript("TB"))

        try sync(claimsOf: a, to: b)
        try sync(claimsOf: b, to: a)

        // From now on both machines agree on the owner.
        await #expect(throws: StoreError.machineNameTaken(name: "mac", claimFile: ".voxmd/claims/mac/id-a.json")) {
            try await store(b, machineName: "mac", machineID: "id-b", clock: late)
                .append([.sample(.todo, "B2")], source: transcript("TB2"))
        }
        try await store(a, machineName: "mac", machineID: "id-a", clock: early)
            .append([.sample(.todo, "A2")], source: transcript("TA2"))
        #expect(try a.read("todos.mac.md").contains("vx:TA2.0"))
        #expect(try !b.read("todos.mac.md").contains("vx:TB2.0"))
    }

    @Test func theMachineIDDecidesWhenTheClaimsAreSimultaneous() async throws {
        let a = try TempDirectory()
        let b = try TempDirectory()
        try await store(a, machineName: "mac", machineID: "id-a").append([.sample()], source: transcript("TA"))
        try await store(b, machineName: "mac", machineID: "id-b").append([.sample()], source: transcript("TB"))
        try sync(claimsOf: a, to: b)
        try sync(claimsOf: b, to: a)

        await #expect(throws: StoreError.self) {
            try await store(b, machineName: "mac", machineID: "id-b").append([.sample()], source: transcript("TB2"))
        }
        try await store(a, machineName: "mac", machineID: "id-a").append([.sample()], source: transcript("TA2"))
    }

    @Test func claimsOfDifferentMachinesAreDifferentFiles() async throws {
        let a = try TempDirectory()
        let b = try TempDirectory()
        try await store(a, machineName: "mac", machineID: "id-a").append([.sample()], source: transcript("TA"))
        try await store(b, machineName: "mac", machineID: "id-b").append([.sample()], source: transcript("TB"))

        #expect(a.exists(".voxmd/claims/mac/id-a.json"))
        #expect(b.exists(".voxmd/claims/mac/id-b.json"))
        #expect(!a.exists(".voxmd/claims/mac/id-b.json"))
    }

    @Test func aLaterMachineIsRefusedWithoutLeavingAClaim() async throws {
        let disk = try TempDirectory()
        try await store(disk, machineName: "mac", machineID: "id-a").append([.sample()], source: transcript("T1"))
        await #expect(throws: StoreError.self) {
            try await store(disk, machineName: "mac", machineID: "id-b").append([.sample()], source: transcript("T2"))
        }
        #expect(!disk.exists(".voxmd/claims/mac/id-b.json"))
    }

    @Test func aNameClaimedByTheFirstVersionIsStillHonoured() async throws {
        let disk = try TempDirectory()
        try FileManager.default.createDirectory(
            at: disk.url.appendingPathComponent(".voxmd/machine-names"), withIntermediateDirectories: true
        )
        try "id-a\n".write(
            to: disk.url.appendingPathComponent(".voxmd/machine-names/mac"), atomically: true, encoding: .utf8
        )

        await #expect(throws: StoreError.machineNameTaken(name: "mac", claimFile: ".voxmd/machine-names/mac")) {
            try await store(disk, machineName: "mac", machineID: "id-b").append([.sample()], source: transcript("T1"))
        }
        try await store(disk, machineName: "mac", machineID: "id-a").append([.sample()], source: transcript("T2"))
        #expect(try disk.read("todos.mac.md").contains("vx:T2.0"))
    }

    // MARK: - Conflicted copies

    @Test func conflictedCopiesAreReportedAndTheirEntriesStillCount() async throws {
        let disk = try TempDirectory()
        try await store(disk, machineName: "mac").append([.sample(.todo, "Task")], source: transcript("T1"))
        let written = try disk.read("todos.mac.md")
        for name in ["todos 2.md", "todos.mac (conflicted copy).md", "todos.sync-conflict-20261215-ABC.md"] {
            try written.write(to: disk.url.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // Files that merely look similar are not conflicts.
        for name in ["todos-archive.md", "todos.linux.md", "todos.md.bak", "project-ideas.mac.md"] {
            try "x".write(to: disk.url.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let layout = MarkdownLayout(root: disk.url, machineName: "mac")
        #expect(layout.conflictedCopies() == [
            "todos 2.md", "todos.mac (conflicted copy).md", "todos.sync-conflict-20261215-ABC.md",
        ])

        // The note in the copy of the file counts as written: a retry does not add it a second time.
        try FileManager.default.removeItem(at: disk.url.appendingPathComponent("todos.mac.md"))
        try await store(disk, machineName: "mac").append([.sample(.todo, "Task")], source: transcript("T1"))
        #expect(!disk.exists("todos.mac.md"))
    }

    // MARK: - Notes from before the name was set

    @Test func adoptingGivesTheSharedFilesTheMachineNameWithoutChangingThem() async throws {
        let disk = try TempDirectory()
        try await store(disk).append(
            [.sample(.todo, "Old"), .sample(.idea, "Idea")], source: transcript("OLD")
        )
        let todos = try disk.read("todos.md")
        let ideas = try disk.read("project-ideas.md")

        let named = store(disk, machineName: "mac")
        let results = try await named.adoptSharedFiles()

        #expect(results == [
            .init(from: "todos.md", to: "todos.mac.md", moved: true),
            .init(from: "project-ideas.md", to: "project-ideas.mac.md", moved: true),
        ])
        #expect(!disk.exists("todos.md"))
        #expect(try disk.read("todos.mac.md") == todos)
        #expect(try disk.read("project-ideas.mac.md") == ideas)

        // New notes now continue in the same file, and a retry of an old one adds nothing.
        try await named.append([.sample(.todo, "New")], source: transcript("NEW"))
        try await named.append([.sample(.todo, "Old")], source: transcript("OLD"))
        let after = try disk.read("todos.mac.md")
        #expect(after.hasPrefix(todos))
        #expect(after.contains("vx:NEW.0"))
        #expect(after.components(separatedBy: "vx:OLD.0").count == 2)

        #expect(try await named.adoptSharedFiles().isEmpty)
    }

    @Test func adoptingNeverMergesTwoFiles() async throws {
        let disk = try TempDirectory()
        try await store(disk).append([.sample(.todo, "Old")], source: transcript("OLD"))
        try await store(disk, machineName: "mac").append([.sample(.todo, "Mine")], source: transcript("MINE"))
        let shared = try disk.read("todos.md")
        let mine = try disk.read("todos.mac.md")

        let results = try await store(disk, machineName: "mac").adoptSharedFiles()

        #expect(results == [.init(from: "todos.md", to: "todos.mac.md", moved: false)])
        #expect(try disk.read("todos.md") == shared)
        #expect(try disk.read("todos.mac.md") == mine)
    }

    @Test func adoptingNeedsAMachineName() async throws {
        let disk = try TempDirectory()
        await #expect(throws: StoreError.machineNameNotSet) {
            try await store(disk).adoptSharedFiles()
        }
    }

    @Test func adoptingIsRefusedForAnotherMachinesName() async throws {
        let disk = try TempDirectory()
        try await store(disk).append([.sample()], source: transcript("OLD"))
        try await store(disk, machineName: "mac", machineID: "id-a").append([.sample()], source: transcript("T1"))

        await #expect(throws: StoreError.self) {
            try await store(disk, machineName: "mac", machineID: "id-b").adoptSharedFiles()
        }
        #expect(disk.exists("todos.md"))
    }
}
