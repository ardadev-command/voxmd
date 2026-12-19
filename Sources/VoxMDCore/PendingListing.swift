import Foundation

/// Plain-text description of unfinished recordings, for `voxmd retry --list`.
public enum PendingListing {
    /// One block per entry: what it is waiting for and why the last attempt failed.
    public static func describe(_ entry: JournalEntry, now: Date, timeZone: TimeZone = .current) -> String {
        var lines = [
            "\(entry.id)  \(timestamp(entry.createdAt, timeZone: timeZone)) (\(age(of: entry.createdAt, now: now)) ago)  "
                + "\(duration(entry.audioDuration))",
            "    waiting for: \(waitingFor(entry.stage)); attempts: \(entry.attempts)",
        ]
        if let error = entry.lastError, !error.isEmpty {
            lines.append("    last error: \(singleLine(error, limit: 200))")
        }
        if let text = entry.transcript?.text, !text.isEmpty {
            lines.append("    heard: \(singleLine(text, limit: 80))")
        }
        return lines.joined(separator: "\n")
    }

    /// What has to happen next for an entry that reached `stage`.
    public static func waitingFor(_ stage: JournalStage) -> String {
        switch stage {
        case .recorded: "transcription"
        case .transcribed: "sorting into notes"
        case .organized: "writing the notes"
        case .done: "nothing"
        }
    }

    /// "45 s", "12 min", "3 h" or "2 d": the largest unit that is at least 1.
    public static func age(of date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "\(seconds) s"
        case ..<3600: return "\(seconds / 60) min"
        case ..<86_400: return "\(seconds / 3600) h"
        default: return "\(seconds / 86_400) d"
        }
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        String(format: "%.1f s of audio", seconds)
    }

    private static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents(in: timeZone, from: date)
        return String(
            format: "%04d-%02d-%02d %02d:%02d",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0
        )
    }

    private static func singleLine(_ text: String, limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}
