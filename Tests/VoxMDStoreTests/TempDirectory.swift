import Foundation
import VoxMDCore

/// A unique scratch directory removed when the value is released.
final class TempDirectory: @unchecked Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voxmd-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func read(_ name: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
    }

    func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }
}

extension NoteItem {
    static func sample(_ category: NoteCategory = .todo, _ title: String = "Sample") -> NoteItem {
        NoteItem(category: category, title: title, body: "\(title) body")
    }
}
