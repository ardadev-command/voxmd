import Foundation
import VoxMDCore

/// Where each category is written and how its file is headed.
public struct MarkdownLayout: Sendable, Equatable {
    public struct Target: Sendable, Equatable {
        public var fileName: String
        public var heading: String

        public init(fileName: String, heading: String) {
            self.fileName = fileName
            self.heading = heading
        }
    }

    public var root: URL
    public var todos: Target
    public var ideas: Target
    public var techNotes: Target

    public init(
        root: URL,
        todos: Target = Target(fileName: "todos.md", heading: "To-dos"),
        ideas: Target = Target(fileName: "project-ideas.md", heading: "Project Ideas"),
        techNotes: Target = Target(fileName: "tech-notes.md", heading: "Tech Notes")
    ) {
        self.root = root
        self.todos = todos
        self.ideas = ideas
        self.techNotes = techNotes
    }

    /// Hidden directory for the journal, lock file and other state.
    public var stateDirectory: URL { root.appendingPathComponent(".voxmd", isDirectory: true) }
    public var inboxDirectory: URL { stateDirectory.appendingPathComponent("inbox", isDirectory: true) }

    func target(for category: NoteCategory) -> Target {
        switch category {
        case .todo: todos
        case .idea: ideas
        case .techNote: techNotes
        }
    }
}

/// Appends organised notes to plain Markdown files.
///
/// - Existing content is never rewritten, only appended to.
/// - Every entry carries a hidden `vx:` marker, which makes appends idempotent.
/// - Writes are atomic (temporary file + rename) and guarded by an inter-process `flock`.
public actor MarkdownStore: NoteStore {
    private let layout: MarkdownLayout
    private let timeZone: TimeZone

    public init(layout: MarkdownLayout, timeZone: TimeZone = .current) {
        self.layout = layout
        self.timeZone = timeZone
    }

    public func append(_ items: [NoteItem], source: Transcript) async throws {
        guard !items.isEmpty else { return }

        let lockURL = layout.stateDirectory.appendingPathComponent("lock")
        try FileLock.withExclusiveLock(at: lockURL) {
            try FileManager.default.createDirectory(at: layout.root, withIntermediateDirectories: true)
            let day = Self.dayString(source.createdAt, in: timeZone)
            let time = Self.timeString(source.createdAt, in: timeZone)

            for category in NoteCategory.allCases {
                let entries = items.enumerated()
                    .filter { $0.element.category == category }
                    .map { (id: "\(source.id).\($0.offset)", item: $0.element) }
                guard !entries.isEmpty else { continue }
                try write(entries, to: layout.target(for: category), category: category, day: day, time: time)
            }
        }
    }

    // MARK: - File handling

    private func write(
        _ entries: [(id: String, item: NoteItem)],
        to target: MarkdownLayout.Target,
        category: NoteCategory,
        day: String,
        time: String
    ) throws {
        let url = layout.root.appendingPathComponent(target.fileName)
        var content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let fresh = entries.filter { !content.contains("vx:\($0.id) ") }
        guard !fresh.isEmpty else { return }

        if content.isEmpty { content = "# \(target.heading)\n" }
        if !content.hasSuffix("\n") { content += "\n" }

        let dayHeading = "## \(day)"
        if Self.lastDayHeading(in: content) != dayHeading {
            content += "\n\(dayHeading)\n"
        }
        for entry in fresh {
            content += Self.render(entry.item, id: entry.id, time: time, category: category)
        }
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func lastDayHeading(in content: String) -> String? {
        content.split(separator: "\n", omittingEmptySubsequences: true)
            .last { $0.hasPrefix("## ") }
            .map(String.init)
    }

    // MARK: - Rendering

    static func render(_ item: NoteItem, id: String, time: String, category: NoteCategory) -> String {
        let marker = "<!-- vx:\(id) \(time) -->"
        let tags = item.tags.map(Self.tag).filter { $0 != "#" }.joined(separator: " ")

        switch category {
        case .todo:
            let text = Self.singleLine(item.body.isEmpty ? item.title : item.body)
            var line = "- [ ] \(text)"
            if let due = item.due.map(Self.singleLine), !due.isEmpty { line += " (due: \(due))" }
            if !tags.isEmpty { line += " \(tags)" }
            return "\(line)  \(marker)\n"

        case .idea, .techNote:
            var block = "\n### \(Self.singleLine(item.title))\n"
            let body = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { block += "\n\(body)\n" }
            var meta: [String] = []
            if let project = item.project.map(Self.singleLine), !project.isEmpty { meta.append("**Project:** \(project)") }
            if !tags.isEmpty { meta.append(tags) }
            if !meta.isEmpty { block += "\n\(meta.joined(separator: " · "))\n" }
            block += "\n\(marker)\n"
            return block
        }
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func tag(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespacesAndNewlines))
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: "-")
        return "#\(cleaned)"
    }

    // MARK: - Dates

    private static func components(_ date: Date, in timeZone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    static func dayString(_ date: Date, in timeZone: TimeZone) -> String {
        let c = components(date, in: timeZone)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func timeString(_ date: Date, in timeZone: TimeZone) -> String {
        let c = components(date, in: timeZone)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}
