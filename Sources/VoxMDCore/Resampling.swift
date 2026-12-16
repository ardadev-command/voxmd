import Foundation

extension AudioClip {
    /// Returns the clip converted to `targetRate` with a windowed-sinc filter.
    /// When downsampling, the filter also removes frequencies the target rate cannot represent.
    public func resampled(to targetRate: Int) -> AudioClip {
        precondition(targetRate > 0, "target sample rate must be positive")
        guard sampleRate != targetRate, sampleRate > 0, !samples.isEmpty else {
            return AudioClip(samples: samples, sampleRate: targetRate)
        }

        let step = Double(sampleRate) / Double(targetRate)
        let cutoff = min(1, 1 / step)
        let radius = 8 / cutoff
        let outputCount = Int((Double(samples.count) / step).rounded())

        var output = [Float]()
        output.reserveCapacity(outputCount)
        for index in 0..<outputCount {
            let center = Double(index) * step
            let first = max(0, Int((center - radius).rounded(.up)))
            let last = min(samples.count - 1, Int((center + radius).rounded(.down)))
            var sum = 0.0
            var weightSum = 0.0
            if first <= last {
                for source in first...last {
                    let distance = Double(source) - center
                    let x = Double.pi * cutoff * distance
                    let sinc = abs(x) < 1e-9 ? 1 : sin(x) / x
                    let window = 0.5 + 0.5 * cos(Double.pi * distance / radius)  // Hann
                    let weight = sinc * window
                    sum += Double(samples[source]) * weight
                    weightSum += weight
                }
            }
            let value = weightSum != 0 ? sum / weightSum : 0
            output.append(Float(max(-1, min(1, value))))
        }
        return AudioClip(samples: output, sampleRate: targetRate)
    }
}
