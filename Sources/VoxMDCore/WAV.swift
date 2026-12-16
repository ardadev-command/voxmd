import Foundation

public enum WAVError: Error, Equatable, CustomStringConvertible {
    case invalid(String)

    public var description: String {
        switch self {
        case .invalid(let reason): "not a supported WAV file (\(reason))"
        }
    }
}

/// WAV reading and writing. Recordings are written as 16-bit PCM mono to keep the journal small.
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

    /// Decodes 16-bit PCM or 32-bit float WAV data. Multiple channels are averaged into one;
    /// the sample rate is left as found (see `AudioClip.resampled(to:)`).
    public static func decode(_ data: Data) throws -> AudioClip {
        let bytes = [UInt8](data)
        guard bytes.count >= 12,
              String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: bytes[8..<12], as: UTF8.self) == "WAVE"
        else { throw WAVError.invalid("missing RIFF/WAVE header") }

        func read16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
        func read32(_ offset: Int) -> Int { read16(offset) | read16(offset + 2) << 16 }

        var format: (encoding: SampleEncoding, channels: Int, sampleRate: Int)?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            let size = read32(offset + 4)
            let body = offset + 8
            switch id {
            case "fmt ":
                guard size >= 16, body + 16 <= bytes.count else { throw WAVError.invalid("truncated fmt chunk") }
                var tag = read16(body)
                if tag == 0xFFFE {  // WAVE_FORMAT_EXTENSIBLE: the real tag starts the sub-format GUID
                    guard size >= 26, body + 26 <= bytes.count else { throw WAVError.invalid("truncated fmt chunk") }
                    tag = read16(body + 24)
                }
                let channels = read16(body + 2)
                let sampleRate = read32(body + 4)
                guard channels > 0, sampleRate > 0 else {
                    throw WAVError.invalid("channel count and sample rate must be positive")
                }
                switch (tag, read16(body + 14)) {
                case (1, 16): format = (.int16, channels, sampleRate)
                case (3, 32): format = (.float32, channels, sampleRate)
                default: throw WAVError.invalid("only 16-bit PCM and 32-bit float are supported")
                }
            case "data":
                guard let format else { throw WAVError.invalid("data chunk before fmt chunk") }
                let end = min(body + size, bytes.count)
                let width = format.encoding == .int16 ? 2 : 4
                let frameSize = width * format.channels
                let frames = (end - body) / frameSize
                var samples = [Float]()
                samples.reserveCapacity(frames)
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<format.channels {
                        let index = body + frame * frameSize + channel * width
                        switch format.encoding {
                        case .int16:
                            sum += Float(Int16(bitPattern: UInt16(read16(index)))) / Float(Int16.max)
                        case .float32:
                            let value = Float(bitPattern: UInt32(read32(index)))
                            sum += value.isFinite ? value : 0
                        }
                    }
                    samples.append(max(-1, min(1, sum / Float(format.channels))))
                }
                return AudioClip(samples: samples, sampleRate: format.sampleRate)
            default:
                break
            }
            offset = body + size + (size % 2)
        }
        throw WAVError.invalid("no data chunk")
    }

    private enum SampleEncoding {
        case int16
        case float32
    }
}
