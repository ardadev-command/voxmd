import Foundation

/// Minimal ULID generator: 48-bit millisecond timestamp + 80 random bits, Crockford base32.
/// IDs sort by creation time at millisecond resolution.
public enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    public static func generate(at date: Date = Date()) -> String {
        var rng = SystemRandomNumberGenerator()
        return generate(at: date, using: &rng)
    }

    public static func generate<R: RandomNumberGenerator>(at date: Date, using rng: inout R) -> String {
        var timestamp = UInt64(max(0, date.timeIntervalSince1970 * 1000))
        var characters = [Character](repeating: "0", count: 26)
        for index in (0..<10).reversed() {
            characters[index] = alphabet[Int(timestamp % 32)]
            timestamp /= 32
        }
        for index in 10..<26 {
            characters[index] = alphabet[Int.random(in: 0..<32, using: &rng)]
        }
        return String(characters)
    }
}
