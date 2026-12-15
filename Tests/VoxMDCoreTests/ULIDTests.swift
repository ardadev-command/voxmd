import Foundation
import Testing
@testable import VoxMDCore

@Suite struct ULIDTests {
    @Test func hasExpectedShape() {
        let id = ULID.generate()
        #expect(id.count == 26)
        let allowed = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        #expect(id.allSatisfy { allowed.contains($0) })
    }

    @Test func sortsByTime() {
        let earlier = ULID.generate(at: Date(timeIntervalSince1970: 1_700_000_000))
        let later = ULID.generate(at: Date(timeIntervalSince1970: 1_700_000_001))
        #expect(earlier < later)
    }

    @Test func isDeterministicForAGivenGenerator() {
        var first = SeededGenerator(seed: 42)
        var second = SeededGenerator(seed: 42)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ULID.generate(at: date, using: &first) == ULID.generate(at: date, using: &second))
    }
}

/// Small deterministic generator (SplitMix64) for tests.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
