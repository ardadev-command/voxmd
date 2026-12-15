import Foundation
import Testing
@testable import VoxMDCore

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
}
