import AVFoundation
import Accelerate

/// How loud some audio is, as ITU-R BS.1770-5 and EBU R 128 define it.
///
/// macOS measures this for its own use, but no public API gives the result.
struct Loudness: Equatable, Sendable {
    /// Integrated, in LUFS. Nil when there is nothing but silence, or too little to tell.
    var integrated: Double?
    /// The highest true peak, in dBTP.
    var peak: Double

    /// Between what Apple asks of podcasts (-16) and what Audible's ACX asks of audiobooks
    /// (from -23 to -18, measured in another way). Louder ones would leave more files short
    /// of it because of their peaks.
    static let target = -18.0
    /// Leaves room for what encoding adds.
    static let highestPeak = -1.0
    /// Not speech: raising the noise of a pause would make it a chapter of hiss.
    static let silence = -50.0

    /// What to add to every sample, in decibels, and how much is missing for the target
    /// because of the peaks.
    var correction: (gain: Double, missing: Double) {
        guard let integrated, integrated > Self.silence else { return (0, 0) }
        let wanted = Self.target - integrated
        let gain = min(wanted, Self.highestPeak - peak)
        return (gain, wanted - gain)
    }
}

/// Measures audio that arrives in buffers of one format.
struct LoudnessMeter {
    /// Shorter ones say little about how loud a chapter is.
    static let shortest = 3.0

    private let sampleRate: Double
    private var filters: [Filter]
    private var peaks: [PeakMeter]
    private let step: Int
    /// Energy of each 100 ms, of all the channels together.
    private var steps: [Double] = []
    private var sum = 0.0
    private var count = 0
    private var frames = 0

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        filters = Array(repeating: Filter(sampleRate: sampleRate), count: channels)
        peaks = Array(repeating: PeakMeter(), count: channels)
        step = Int((sampleRate / 10).rounded())
    }

    mutating func add(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let length = Int(buffer.frameLength)
        var energy = [Double](repeating: 0, count: length)
        for channel in filters.indices {
            let samples = UnsafeBufferPointer(start: data[channel], count: length)
            peaks[channel].add(samples)
            filters[channel].addEnergy(of: samples, to: &energy)
        }
        frames += length
        for value in energy {
            sum += value
            count += 1
            if count == step {
                steps.append(sum)
                (sum, count) = (0, 0)
            }
        }
    }

    var result: Loudness {
        let peak = peaks.map(\.highest).max() ?? 0
        return Loudness(
            integrated: Double(frames) >= Self.shortest * sampleRate ? integrated : nil,
            peak: peak > 0 ? 20 * log10(Double(peak)) : -.infinity)
    }

    /// The mean of the 400 ms blocks that are neither silence nor much quieter than the rest.
    private var integrated: Double? {
        guard steps.count >= 4 else { return nil }
        let blocks = (3..<steps.count).map {
            (steps[$0 - 3] + steps[$0 - 2] + steps[$0 - 1] + steps[$0]) / Double(4 * step)
        }
        func level(_ energy: Double) -> Double { -0.691 + 10 * log10(energy) }
        func mean(above gate: Double) -> Double? {
            let loud = blocks.filter { level($0) > gate }
            return loud.isEmpty ? nil : loud.reduce(0, +) / Double(loud.count)
        }
        return mean(above: -70).flatMap { mean(above: level($0) - 10) }.map(level)
    }
}

/// The K weighting: a high shelf for the effect of the head, and a high pass.
private struct Filter {
    private struct Biquad {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var z1 = 0.0, z2 = 0.0

        @inline(__always) mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    private var shelf: Biquad
    private var highPass: Biquad

    /// The standard only lists the coefficients for 48 kHz. These are the analogue filters
    /// behind them, which give the same ones there and the right ones at other rates.
    init(sampleRate: Double) {
        var k = tan(.pi * 1681.974450955533 / sampleRate)
        var q = 0.7071752369554196
        let high = pow(10, 3.999843853973347 / 20)
        let band = pow(high, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        shelf = Biquad(
            b0: (high + band * k / q + k * k) / a0, b1: 2 * (k * k - high) / a0,
            b2: (high - band * k / q + k * k) / a0, a1: 2 * (k * k - 1) / a0,
            a2: (1 - k / q + k * k) / a0)
        k = tan(.pi * 38.13547087602444 / sampleRate)
        q = 0.5003270373238773
        a0 = 1 + k / q + k * k
        highPass = Biquad(
            b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
    }

    mutating func addEnergy(of samples: UnsafeBufferPointer<Float>, to energy: inout [Double]) {
        // Copies, so that the compiler can keep them in registers.
        var (first, second) = (shelf, highPass)
        energy.withUnsafeMutableBufferPointer { energy in
            for index in samples.indices {
                let value = second.process(first.process(Double(samples[index])))
                energy[index] += value * value
            }
        }
        (shelf, highPass) = (first, second)
    }
}

/// The peak between samples, found by looking at three points between each two.
private struct PeakMeter {
    private static let taps = 12
    /// A windowed sinc, one part for each point.
    private static let parts: [[Float]] = (1..<4).map { point in
        (0..<taps).map { tap in
            let x = Double(tap) - Double(taps / 2 - 1) - Double(point) / 4
            let window = 0.5 + 0.5 * cos(.pi * x / Double(taps / 2))
            return Float(sin(.pi * x) / (.pi * x) * window)
        }
    }
    /// How much higher than its samples it can be at most.
    private static let most = parts.map { $0.reduce(0) { $0 + abs($1) } }.max()!

    private(set) var highest: Float = 0
    private var last = [Float](repeating: 0, count: taps - 1)

    mutating func add(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        let input = last + samples
        last = Array(input.suffix(Self.taps - 1))
        let peak = vDSP.maximumMagnitude(input)
        highest = max(highest, peak)
        // Most of a book is far from its highest peak.
        guard peak * Self.most > highest else { return }
        for part in Self.parts {
            highest = max(highest, vDSP.maximumMagnitude(vDSP.correlate(input, withKernel: part)))
        }
    }
}
