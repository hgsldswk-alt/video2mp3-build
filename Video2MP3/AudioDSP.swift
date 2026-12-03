import Accelerate
import Foundation

struct WaveformMeter {
    private(set) var peaks: [Float]
    private(set) var largest: Float = 0
    let seconds: Double

    init(seconds: Double, buckets: Int = 96) {
        self.seconds = seconds
        peaks = Array(repeating: 0, count: buckets)
    }

    mutating func consume(_ samples: [Float], channels: Int, rate: Double, offset: Double) {
        guard seconds > 0, !peaks.isEmpty else { return }
        for frame in 0..<(samples.count / channels) {
            let position = (offset + Double(frame) / rate) / seconds
            let index = max(0, min(peaks.count - 1, Int(position * Double(peaks.count))))
            let base = frame * channels
            for channel in 0..<channels {
                let magnitude = abs(samples[base + channel])
                peaks[index] = max(peaks[index], magnitude)
                largest = max(largest, magnitude)
            }
        }
    }
}

struct LoudnessMeter {
    private struct Filter {
        let b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var z1 = 0.0, z2 = 0.0

        mutating func sample(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        static func shelf(_ rate: Double) -> Self {
            let k = tan(Double.pi * 1681.974450955533 / rate)
            let q = 0.7071752369554196
            let h = pow(10.0, 3.999843853973347 / 20)
            let m = pow(h, 0.4996667741545416)
            let a = 1 + k / q + k * k
            return Self(b0: (h + m * k / q + k * k) / a, b1: 2 * (k * k - h) / a,
                        b2: (h - m * k / q + k * k) / a, a1: 2 * (k * k - 1) / a,
                        a2: (1 - k / q + k * k) / a)
        }

        static func highPass(_ rate: Double) -> Self {
            let k = tan(Double.pi * 38.13547087602444 / rate)
            let q = 0.5003270373238773
            let a = 1 + k / q + k * k
            return Self(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a, a2: (1 - k / q + k * k) / a)
        }
    }

    private var shelves: [Filter]
    private var passes: [Filter]
    private var blocks = [0.0, 0, 0, 0]
    private var sums = Array(repeating: 0.0, count: 1201)
    private var counts = Array(repeating: 0, count: 1201)
    private var blockIndex = 0
    private var blockCount = 0
    private var frame = 0
    private var energy = 0.0
    private let framesPerBlock: Int

    init(rate: Double, channels: Int) {
        framesPerBlock = max(1, Int((rate * 0.1).rounded()))
        shelves = Array(repeating: .shelf(rate), count: channels)
        passes = Array(repeating: .highPass(rate), count: channels)
    }

    mutating func consume(_ samples: [Float]) {
        let channels = shelves.count
        for index in stride(from: 0, to: samples.count, by: channels) {
            for channel in 0..<channels {
                let filtered = shelves[channel].sample(Double(samples[index + channel]))
                let y = passes[channel].sample(filtered)
                energy += y * y
            }
            frame += 1
            if frame == framesPerBlock { closeBlock() }
        }
    }

    private mutating func closeBlock() {
        blocks[blockIndex] = energy / Double(framesPerBlock)
        blockIndex = (blockIndex + 1) % blocks.count
        blockCount += 1
        frame = 0
        energy = 0
        guard blockCount >= blocks.count else { return }
        let mean = blocks.reduce(0, +) / Double(blocks.count)
        let lufs = -0.691 + 10 * log10(mean)
        guard lufs.isFinite, lufs >= -70 else { return }
        let bucket = min(sums.count - 1, Int((lufs + 70) * 10))
        sums[bucket] += mean
        counts[bucket] += 1
    }

    func integrated() -> Double? {
        let count = counts.reduce(0, +)
        guard count > 0 else { return nil }
        let absolute = -0.691 + 10 * log10(sums.reduce(0, +) / Double(count))
        let bucket = min(sums.count - 1, max(0, Int(((absolute - 10) + 70) * 10)))
        let gatedCount = counts[bucket...].reduce(0, +)
        guard gatedCount > 0 else { return nil }
        return -0.691 + 10 * log10(sums[bucket...].reduce(0, +) / Double(gatedCount))
    }
}

struct PeakMeter {
    private static let taps = 16
    private static let phases: [[Double]] = (1...3).map { phase in
        let point = 7.0 + Double(phase) / 4
        let taps = (0..<16).map { tap in
            let distance = point - Double(tap)
            let window = 0.42 - 0.5 * cos(2 * .pi * Double(tap) / 15) + 0.08 * cos(4 * .pi * Double(tap) / 15)
            return sin(.pi * distance) / (.pi * distance) * window
        }
        let scale = taps.reduce(0, +)
        return taps.map { $0 / scale }
    }

    private let channels: Int
    private var previous: [[Double]]
    private(set) var peak = 0.0

    init(channels: Int) {
        self.channels = channels
        previous = Array(repeating: Array(repeating: 0, count: Self.taps - 1), count: channels)
    }

    mutating func consume(_ samples: [Float]) {
        let count = samples.count / channels
        guard count > 0 else { return }
        var output = [Double](repeating: 0, count: count)
        for channel in 0..<channels {
            var input = previous[channel]
            input.reserveCapacity(Self.taps - 1 + count)
            for frame in 0..<count { input.append(Double(samples[frame * channels + channel])) }
            var magnitude = 0.0
            vDSP_maxmgvD(input, 1, &magnitude, vDSP_Length(input.count))
            peak = max(peak, magnitude)
            for phase in Self.phases {
                vDSP_convD(input, 1, phase, 1, &output, 1, vDSP_Length(count), vDSP_Length(Self.taps))
                vDSP_maxmgvD(output, 1, &magnitude, vDSP_Length(count))
                peak = max(peak, magnitude)
            }
            previous[channel] = Array(input.suffix(Self.taps - 1))
        }
    }

    mutating func finish() { consume(Array(repeating: 0, count: Self.taps * channels)) }
}
