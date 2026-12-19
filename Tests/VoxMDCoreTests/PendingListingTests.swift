import Foundation
import Testing
@testable import VoxMDCore

@Suite struct PendingListingTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let created = Date(timeIntervalSince1970: 1_797_000_000)  // 2026-12-11 14:40 UTC

    @Test func describesAnEntryThatNeverGotTranscribed() {
        let entry = JournalEntry(
            id: "01ABC", createdAt: created, audioDuration: 5.64, attempts: 3,
            lastError: "The speech model was not found at /models/x.bin.\nDownload it first."
        )
        let text = PendingListing.describe(entry, now: created.addingTimeInterval(7_500), timeZone: utc)

        #expect(text == """
            01ABC  2026-12-11 14:40 (2 h ago)  5.6 s of audio
                waiting for: transcription; attempts: 3
                last error: The speech model was not found at /models/x.bin. Download it first.
            """)
    }

    @Test func showsWhatWasHeardOnceTranscribed() {
        let transcript = Transcript(id: "01ABC", text: "call the dentist tomorrow", language: "en", createdAt: created)
        let entry = JournalEntry(id: "01ABC", createdAt: created, audioDuration: 2, stage: .transcribed, transcript: transcript)
        let text = PendingListing.describe(entry, now: created, timeZone: utc)

        #expect(text.contains("waiting for: sorting into notes; attempts: 0"))
        #expect(text.contains("heard: call the dentist tomorrow"))
        #expect(!text.contains("last error"))
    }

    @Test func cutsLongErrorsOnOneLine() {
        let entry = JournalEntry(id: "x", createdAt: created, audioDuration: 1, lastError: String(repeating: "a", count: 500))
        let line = PendingListing.describe(entry, now: created, timeZone: utc)
            .split(separator: "\n").first { $0.contains("last error") }!
        #expect(line.count < 230)
        #expect(line.hasSuffix("…"))
    }

    @Test func ageUsesTheLargestWholeUnit() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        #expect(PendingListing.age(of: now.addingTimeInterval(-45), now: now) == "45 s")
        #expect(PendingListing.age(of: now.addingTimeInterval(-600), now: now) == "10 min")
        #expect(PendingListing.age(of: now.addingTimeInterval(-3 * 3600), now: now) == "3 h")
        #expect(PendingListing.age(of: now.addingTimeInterval(-3 * 86_400), now: now) == "3 d")
        #expect(PendingListing.age(of: now.addingTimeInterval(60), now: now) == "0 s")
    }
}
