import Foundation

public enum WAVError: Error, Equatable {
    case invalid(String)
}

/// 16-bit PCM mono WAV encoding, used to keep raw recordings in the journal.
public enum WAV {
    public static func encode(_ clip: AudioClip) -> Data {
        let dataSize = clip.samples.count * 2
        var bytes = [UInt8]()
        bytes.reserveCapacity(44 + dataSize)

        func append32(_ value: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { bytes.append(UInt8((value >> UInt32(shift)) & 0xFF)) } }
        func append16(_ value: UInt16) { bytes.append(UInt8(value & 0xFF)); bytes.append(UInt8(value >> 8)) }

        bytes.append(contentsOf: Array("RIFF".utf8))
        append32(UInt32(36 + dataSize))
        bytes.append(contentsOf: Array("WAVE".utf8))
        bytes.append(contentsOf: Array("fmt ".utf8))
        append32(16)                                   // fmt chunk size
        append16(1)                                    // PCM
        append16(1)                                    // mono
        append32(UInt32(clip.sampleRate))
        append32(UInt32(clip.sampleRate * 2))          // byte rate
        append16(2)                                    // block align
        append16(16)                                   // bits per sample
        bytes.append(contentsOf: Array("data".utf8))
        append32(UInt32(dataSize))
        for sample in clip.samples {
            let clamped = max(-1, min(1, sample))
            let value = Int16((clamped * Float(Int16.max)).rounded())
            append16(UInt16(bitPattern: value))
        }
        return Data(bytes)
    }

    public static func decode(_ data: Data) throws -> AudioClip {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: bytes[8..<12], as: UTF8.self) == "WAVE"
        else { throw WAVError.invalid("missing RIFF/WAVE header") }

        func read16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        func read32(_ offset: Int) -> Int { read16(offset) | read16(offset + 2) << 16 }

        var sampleRate: Int?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let size = read32(offset + 4)
            let body = offset + 8
            switch id {
            case "fmt ":
                guard body + 16 <= bytes.count else { throw WAVError.invalid("truncated fmt chunk") }
                guard read16(body) == 1, read16(body + 2) == 1, read16(body + 14) == 16 else {
                    throw WAVError.invalid("only 16-bit PCM mono is supported")
                }
                sampleRate = read32(body + 4)
            case "data":
                guard let sampleRate else { throw WAVError.invalid("data chunk before fmt chunk") }
                let end = min(body + size, bytes.count)
                var samples = [Float]()
                samples.reserveCapacity((end - body) / 2)
                var index = body
                while index + 1 < end {
                    let value = Int16(bitPattern: UInt16(read16(index)))
                    samples.append(Float(value) / Float(Int16.max))
                    index += 2
                }
                return AudioClip(samples: samples, sampleRate: sampleRate)
            default:
                break
            }
            offset = body + size + (size % 2)
        }
        throw WAVError.invalid("no data chunk")
    }
}
