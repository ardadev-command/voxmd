import Foundation
import Testing
@testable import VoxMDCore

@Suite struct AudioLevelTests {
    @Test func peakIsTheLargestMagnitude() {
        let clip = AudioClip(samples: [0.1, -0.5, 0.25])
        #expect(clip.peak == 0.5)
        #expect(abs(clip.peakDB - -6.02) < 0.01)
    }

    @Test func silenceHasNoLevel() {
        #expect(AudioClip(samples: [0, 0]).peakDB == -.infinity)
        #expect(AudioClip(samples: []).peakDB == -.infinity)
    }
}

@Suite struct WAVTests {
    @Test func roundTripsSamplesWithinQuantisationError() throws {
        let samples: [Float] = [0, 0.5, -0.5, 1, -1, 0.123]
        let decoded = try WAV.decode(WAV.encode(AudioClip(samples: samples)))
        #expect(decoded.sampleRate == 16_000)
        #expect(decoded.samples.count == samples.count)
        for (original, restored) in zip(samples, decoded.samples) {
            #expect(abs(original - restored) < 0.001)
        }
    }

    @Test func clampsOutOfRangeSamples() throws {
        let decoded = try WAV.decode(WAV.encode(AudioClip(samples: [2, -2])))
        #expect(decoded.samples == [1, -1])
    }

    @Test func writesCanonicalHeader() {
        let data = WAV.encode(AudioClip(samples: [0, 0]))
        #expect(data.count == 44 + 4)
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
    }

    @Test func rejectsGarbage() {
        #expect(throws: WAVError.self) { try WAV.decode(Data("not a wav file".utf8)) }
    }

    @Test func reportsDuration() {
        let clip = AudioClip(samples: [Float](repeating: 0, count: 8_000))
        #expect(clip.duration == 0.5)
    }

    /// Builds a WAV file with an arbitrary format header around raw sample bytes.
    private func wav(tag: UInt16, channels: UInt16, bits: UInt16, payload: [UInt8]) -> Data {
        var bytes = [UInt8]()
        func u16(_ v: UInt16) { bytes += [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func u32(_ v: UInt32) { u16(UInt16(v & 0xFFFF)); u16(UInt16(v >> 16)) }
        bytes += Array("RIFF".utf8); u32(UInt32(36 + payload.count)); bytes += Array("WAVE".utf8)
        bytes += Array("fmt ".utf8); u32(16)
        u16(tag); u16(channels); u32(48_000)
        u32(48_000 * UInt32(channels) * UInt32(bits / 8)); u16(channels * bits / 8); u16(bits)
        bytes += Array("data".utf8); u32(UInt32(payload.count)); bytes += payload
        return Data(bytes)
    }

    @Test func averagesStereoIntoMono() throws {
        // Two frames: (max, 0) and (max, max).
        let data = wav(tag: 1, channels: 2, bits: 16, payload: [0xFF, 0x7F, 0, 0, 0xFF, 0x7F, 0xFF, 0x7F])
        let clip = try WAV.decode(data)
        #expect(clip.sampleRate == 48_000)
        #expect(clip.samples == [0.5, 1])
    }

    @Test func readsFloat32Samples() throws {
        let payload = [Float(0.25), -0.75].flatMap { value in
            withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
        }
        let clip = try WAV.decode(wav(tag: 3, channels: 1, bits: 32, payload: payload))
        #expect(clip.samples == [0.25, -0.75])
    }

    @Test func rejectsUnsupportedBitDepths() {
        #expect(throws: WAVError.self) { try WAV.decode(wav(tag: 1, channels: 1, bits: 24, payload: [0, 0, 0])) }
    }

    @Test func rejectsZeroChannels() {
        #expect(throws: WAVError.self) { try WAV.decode(wav(tag: 1, channels: 0, bits: 16, payload: [0, 0])) }
    }
}

@Suite struct ResamplingTests {
    private func sine(frequency: Double, rate: Int) -> AudioClip {
        AudioClip(
            samples: (0..<rate).map { Float(0.8 * sin(2 * .pi * frequency * Double($0) / Double(rate))) },
            sampleRate: rate
        )
    }

    private func rms(_ clip: AudioClip) -> Float {
        let middle = clip.samples[(clip.samples.count / 4)..<(clip.samples.count * 3 / 4)]
        return (middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count)).squareRoot()
    }

    @Test func sameRateIsUntouched() {
        let clip = AudioClip(samples: [0.1, -0.2, 0.3])
        #expect(clip.resampled(to: 16_000) == clip)
    }

    @Test(arguments: [8_000, 22_050, 44_100, 48_000])
    func preservesDuration(rate: Int) {
        let output = AudioClip(samples: [Float](repeating: 0, count: rate), sampleRate: rate).resampled(to: 16_000)
        #expect(output.sampleRate == 16_000)
        #expect(output.samples.count == 16_000)
    }

    @Test func keepsSpeechBandFrequencies() {
        let output = sine(frequency: 440, rate: 48_000).resampled(to: 16_000)
        #expect(abs(rms(output) - 0.566) < 0.03)
    }

    @Test func removesFrequenciesAboveTheNewNyquist() {
        let output = sine(frequency: 14_000, rate: 48_000).resampled(to: 16_000)
        #expect(rms(output) < 0.05)
    }
}
