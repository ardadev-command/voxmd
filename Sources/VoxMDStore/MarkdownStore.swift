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
    /// When set, this machine writes `todos.<name>.md` instead of `todos.md` (and likewise for the other
    /// files). Each file then has a single writer, which is what keeps a sync service from ever having to
    /// merge two versions of it.
    public var machineName: String?

    public init(
        root: URL,
        todos: Target = Target(fileName: "todos.md", heading: "To-dos"),
        ideas: Target = Target(fileName: "project-ideas.md", heading: "Project Ideas"),
        techNotes: Target = Target(fileName: "tech-notes.md", heading: "Tech Notes"),
        machineName: String? = nil
    ) {
        self.root = root
        self.todos = todos
        self.ideas = ideas
        self.techNotes = techNotes
        self.machineName = machineName
    }

    /// Hidden directory for the journal, lock file and other state.
    public var stateDirectory: URL { root.appendingPathComponent(".voxmd", isDirectory: true) }
    public var inboxDirectory: URL { stateDirectory.appendingPathComponent("inbox", isDirectory: true) }

    /// `todos.md` becomes `todos.mac.md`; a name without an extension gets the machine at the end.
    static func fileName(_ name: String, machine: String) -> String {
        let url = URL(fileURLWithPath: name)
        let stem = url.deletingPathExtension().lastPathComponent
        return url.pathExtension.isEmpty ? "\(stem).\(machine)" : "\(stem).\(machine).\(url.pathExtension)"
    }

    /// The file this machine appends to.
    func url(for target: Target) -> URL {
        root.appendingPathComponent(machineName.map { Self.fileName(target.fileName, machine: $0) } ?? target.fileName)
    }

    /// Every file in the folder that can hold entries of this target: the shared file and those of all machines.
    func existingFiles(for target: Target) -> [URL] {
        let url = URL(fileURLWithPath: target.fileName)
        let prefix = url.deletingPathExtension().lastPathComponent + "."
        let suffix = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted()
            .filter { $0 == target.fileName || ($0.hasPrefix(prefix) && $0.hasSuffix(suffix) && $0.count > prefix.count + suffix.count) }
            .map { root.appendingPathComponent($0) }
    }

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
/// - With a machine name, the files are named after the machine, so machines sharing a synced folder never
///   write the same file. Entries are still recognised in every machine's file, and in the shared one.
public actor MarkdownStore: NoteStore {
    private let layout: MarkdownLayout
    private let timeZone: TimeZone
    private let machineID: String

    public init(layout: MarkdownLayout, timeZone: TimeZone = .current, machineID: String = MachineID.current()) {
        self.layout = layout
        self.timeZone = timeZone
        self.machineID = machineID
    }

    public func append(_ items: [NoteItem], source: Transcript) async throws {
        guard !items.isEmpty else { return }

        let lockURL = layout.stateDirectory.appendingPathComponent("lock")
        try FileLock.withExclusiveLock(at: lockURL) {
            try FileManager.default.createDirectory(at: layout.root, withIntermediateDirectories: true)
            try claimMachineName()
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

    // MARK: - Machine name

    /// Records that this machine owns `machine_name`, or fails if another machine does. The usual cause is a
    /// config file copied to a second machine. Best effort: it relies on the sync service delivering the file.
    private func claimMachineName() throws {
        guard let name = layout.machineName else { return }
        let relative = ".voxmd/machine-names/\(name)"
        let url = layout.root.appendingPathComponent(relative)
        if let owner = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           !owner.isEmpty {
            guard owner == machineID else { throw StoreError.machineNameTaken(name: name, claimFile: relative) }
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try machineID.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - File handling

    private func write(
        _ entries: [(id: String, item: NoteItem)],
        to target: MarkdownLayout.Target,
        category: NoteCategory,
        day: String,
        time: String
    ) throws {
        let url = layout.url(for: target)
        var content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let elsewhere = layout.existingFiles(for: target)
            .filter { $0.lastPathComponent != url.lastPathComponent }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        let fresh = entries.filter { entry in
            let marker = "vx:\(entry.id) "
            return !content.contains(marker) && !elsewhere.contains { $0.contains(marker) }
        }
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
