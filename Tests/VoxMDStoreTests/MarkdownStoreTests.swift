import Foundation
import Testing
import VoxMDCore
@testable import VoxMDStore

@Suite struct MarkdownStoreTests {
    // 2026-12-15 10:30:00 UTC
    private static let morning = Date(timeIntervalSince1970: 1_797_330_600)
    private static let utc = TimeZone(identifier: "UTC")!

    private func makeStore(_ dir: TempDirectory) -> MarkdownStore {
        MarkdownStore(layout: MarkdownLayout(root: dir.url), timeZone: Self.utc)
    }

    private func transcript(_ id: String, at date: Date = morning) -> Transcript {
        Transcript(id: id, text: "irrelevant", createdAt: date)
    }

    @Test func createsHeadedFilesAndRoutesItemsByCategory() async throws {
        let dir = try TempDirectory()
        let store = makeStore(dir)
        try await store.append([
            NoteItem(category: .todo, title: "Milk", body: "Buy milk"),
            NoteItem(category: .idea, title: "Voice notes", body: "Sort speech into files", tags: ["Swift", "CLI Tool"], project: "voxmd"),
            NoteItem(category: .techNote, title: "flock", body: "Locks are per open file description"),
        ], source: transcript("T1"))

        #expect(try dir.read("todos.md") == """
        # To-dos

        ## 2026-12-15
        - [ ] Buy milk  <!-- vx:T1.0 10:30 -->

        """)
        #expect(try dir.read("project-ideas.md") == """
        # Project Ideas

        ## 2026-12-15

        ### Voice notes

        Sort speech into files

        **Project:** voxmd · #swift #cli-tool

        <!-- vx:T1.1 10:30 -->

        """)
        #expect(try dir.read("tech-notes.md").contains("### flock"))
    }

    @Test func keepsTodoOnOneLineWithDueDateAndTags() async throws {
        let dir = try TempDirectory()
        try await makeStore(dir).append([
            NoteItem(category: .todo, title: "Invoice", body: "Pay the invoice\nfor March", tags: ["#money"], due: "by Friday"),
        ], source: transcript("T1"))

        #expect(try dir.read("todos.md").contains("- [ ] Pay the invoice for March (due: by Friday) #money  <!-- vx:T1.0 10:30 -->"))
    }

    @Test func appendsToTheSameDaySection() async throws {
        let dir = try TempDirectory()
        let store = makeStore(dir)
        try await store.append([.sample(.todo, "One")], source: transcript("T1"))
        try await store.append([.sample(.todo, "Two")], source: transcript("T2", at: Self.morning + 3600))

        let todos = try dir.read("todos.md")
        #expect(todos.components(separatedBy: "## 2026-12-15").count == 2)
        #expect(todos.contains("One body"))
        #expect(todos.contains("Two body"))
        #expect(todos.firstRange(of: "One body")!.lowerBound < todos.firstRange(of: "Two body")!.lowerBound)
    }

    @Test func startsANewSectionOnANewDay() async throws {
        let dir = try TempDirectory()
        let store = makeStore(dir)
        try await store.append([.sample(.todo, "One")], source: transcript("T1"))
        try await store.append([.sample(.todo, "Two")], source: transcript("T2", at: Self.morning + 86_400))

        let todos = try dir.read("todos.md")
        #expect(todos.contains("## 2026-12-15"))
        #expect(todos.contains("## 2026-12-16"))
    }

    @Test func usesTheConfiguredTimeZoneForDayAndTime() async throws {
        let dir = try TempDirectory()
        let store = MarkdownStore(layout: MarkdownLayout(root: dir.url), timeZone: TimeZone(identifier: "Europe/Istanbul")!)
        try await store.append([.sample(.todo, "Late")], source: transcript("T1", at: Self.morning + 14 * 3600))

        // 10:30 UTC + 14 h = 00:30 next day in UTC+3 -> 03:30 on the 16th
        #expect(try dir.read("todos.md").contains("## 2026-12-16"))
        #expect(try dir.read("todos.md").contains("03:30"))
    }

    @Test func appendingTheSameSourceTwiceIsIdempotent() async throws {
        let dir = try TempDirectory()
        let store = makeStore(dir)
        let items: [NoteItem] = [.sample(.todo, "One"), .sample(.idea, "Idea")]
        try await store.append(items, source: transcript("T1"))
        let before = (try dir.read("todos.md"), try dir.read("project-ideas.md"))
        try await store.append(items, source: transcript("T1"))

        #expect(try dir.read("todos.md") == before.0)
        #expect(try dir.read("project-ideas.md") == before.1)
    }

    @Test func markerForT1DoesNotShadowT10() async throws {
        let dir = try TempDirectory()
        let store = makeStore(dir)
        try await store.append([.sample(.todo, "First")], source: transcript("T1"))
        try await store.append([.sample(.todo, "Tenth")], source: transcript("T1.0"))   // marker "T1.0.0"
        try await store.append([.sample(.todo, "Other")], source: transcript("T10"))

        let todos = try dir.read("todos.md")
        #expect(todos.contains("Tenth body"))
        #expect(todos.contains("Other body"))
    }

    @Test func preservesExistingUserContent() async throws {
        let dir = try TempDirectory()
        let existing = "# My own list\n\n- [ ] hand-written item\n"
        try existing.write(to: dir.url.appendingPathComponent("todos.md"), atomically: true, encoding: .utf8)

        try await makeStore(dir).append([.sample(.todo, "New")], source: transcript("T1"))

        let todos = try dir.read("todos.md")
        #expect(todos.hasPrefix(existing))
        #expect(!todos.contains("# To-dos"))
        #expect(todos.contains("New body"))
    }

    @Test func ignoresAnEmptyBatch() async throws {
        let dir = try TempDirectory()
        try await makeStore(dir).append([], source: transcript("T1"))
        #expect(!dir.exists("todos.md"))
    }

    @Test func concurrentWritersLoseNothing() async throws {
        let dir = try TempDirectory()
        let layout = MarkdownLayout(root: dir.url)
        let count = 24

        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<count {
                group.addTask {
                    // A separate store per task exercises the inter-process lock path.
                    let store = MarkdownStore(layout: layout, timeZone: Self.utc)
                    try await store.append([.sample(.todo, "Item \(index)")], source: transcript("W\(index)"))
                }
            }
            try await group.waitForAll()
        }

        let todos = try dir.read("todos.md")
        for index in 0..<count { #expect(todos.contains("vx:W\(index).0 ")) }
        #expect(todos.components(separatedBy: "## 2026-12-15").count == 2)
        #expect(todos.components(separatedBy: "# To-dos").count == 2)
    }
}
