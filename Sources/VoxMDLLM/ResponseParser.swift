import Foundation
import VoxMDCore

/// Extracts note items from model output, which may wrap the JSON in reasoning, prose or code fences.
///
/// Anything that cannot be understood throws. Only an explicit `"items": []` yields an empty array,
/// otherwise a bad reply would mark a recording as done and its content would never reach the notes.
enum ResponseParser {
    private struct Payload: Decodable {
        var items: [RawItem]
    }

    private struct RawItem: Decodable {
        var category: String?
        var title: String?
        var body: String?
        var tags: [String]?
        var project: String?
        var due: String?
    }

    static func items(from content: String) throws -> [NoteItem] {
        let text = try removingReasoning(content)
        let decoder = JSONDecoder()
        // The last valid object wins: models sometimes show an example before the real answer.
        for candidate in jsonObjects(in: text).reversed() {
            if let payload = try? decoder.decode(Payload.self, from: Data(candidate.utf8)) {
                return try payload.items.map(normalise)
            }
        }
        throw LLMError.invalidResponse("no JSON object with an \"items\" array in: \(snippet(content))")
    }

    static func snippet(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > 300 ? String(flat.prefix(300)) + "…" : flat
    }

    private static func removingReasoning(_ content: String) throws -> String {
        var text = content
        while let open = text.range(of: "<think>") {
            guard let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) else {
                throw LLMError.invalidResponse("the reply ends inside a <think> block")
            }
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return text
    }

    /// Every top-level `{...}` span in `text`, ignoring braces inside JSON strings.
    private static func jsonObjects(in text: String) -> [Substring] {
        var objects: [Substring] = []
        var depth = 0
        var start = text.startIndex
        var inString = false
        var escaped = false

        for index in text.unicodeScalars.indices {
            let scalar = text.unicodeScalars[index]
            if inString {
                if escaped {
                    escaped = false
                } else if scalar == "\\" {
                    escaped = true
                } else if scalar == "\"" {
                    inString = false
                }
                continue
            }
            switch scalar {
            case "\"" where depth > 0:
                inString = true
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}" where depth > 0:
                depth -= 1
                if depth == 0 { objects.append(text[start...index]) }
            default:
                break
            }
        }
        return objects
    }

    private static func normalise(_ raw: RawItem) throws -> NoteItem {
        let body = clean(raw.body) ?? ""
        guard let title = clean(raw.title) ?? (body.isEmpty ? nil : String(body.prefix(60))) else {
            throw LLMError.invalidResponse("an item has neither a title nor a body")
        }
        return NoteItem(
            category: raw.category.flatMap(NoteCategory.init(rawValue:)) ?? .techNote,
            title: title,
            body: body,
            tags: (raw.tags ?? []).compactMap(clean),
            project: clean(raw.project),
            due: clean(raw.due)
        )
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.lowercased() != "null"
        else { return nil }
        return trimmed
    }
}
