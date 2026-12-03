import AVFoundation
import CoreGraphics
import XCTest

enum EffectAudio {
    static let rate = 44_100.0
    private static let fftSize = 4096
    private static let bins = 160
    private static let columns = 256
    private static let taper = (0..<fftSize).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(fftSize - 1)) }

    static func write(_ url: URL, seconds: Double, frequency: (Double) -> Double,
                      gain: (Double) -> Double, noise: Double = 0) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        let count = Int(seconds * rate)
        var phase = 0.0
        var seed: UInt32 = 0x19253821
        for start in stride(from: 0, to: count, by: 4096) {
            let length = min(4096, count - start)
            buffer.frameLength = AVAudioFrameCount(length)
            for i in 0..<length {
                let time = Double(start + i) / rate
                phase = (phase + 2 * .pi * frequency(time) / rate).truncatingRemainder(dividingBy: 2 * .pi)
                seed = 1_664_525 &* seed &+ 1_013_904_223
                let background = (Double(seed >> 8) / 8_388_608 - 1) * noise
                let voiced = sin(phase) * 0.38 + sin(2 * phase) * 0.14 + sin(3 * phase) * 0.07
                let s = voiced * gain(time) + background
                channel[i] = Float(s)
            }
            try file.write(from: buffer)
        }
    }

    struct Signal {
        let file: AVAudioFile
        let buffer: AVAudioPCMBuffer
        var rate: Double { file.processingFormat.sampleRate }
        var duration: Double { Double(file.length) / rate }

        init(_ url: URL) throws {
            file = try AVAudioFile(forReading: url)
            buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(fftSize)))
        }

        func window(_ time: Double) throws -> [Double] {
            let start = max(0, Int64((time * rate).rounded()) - Int64(fftSize / 2))
            let toRead = min(Int64(fftSize), file.length - start)
            guard toRead > 0 else { throw SignalError.unreadable }
            file.framePosition = start
            try file.read(into: buffer, frameCount: AVAudioFrameCount(toRead))
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            let values = (0..<Int(buffer.frameLength)).map { Double(samples[$0]) }
            guard values.allSatisfy(\.isFinite) else { throw SignalError.unreadable }
            return values
        }

        func peak(at time: Double) throws -> Double {
            let spectrum = EffectAudio.magnitude(try window(time))
            let bin = try XCTUnwrap((7..<90).max { spectrum[$0] < spectrum[$1] })
            let left = spectrum[bin - 1], center = spectrum[bin], right = spectrum[bin + 1]
            guard center > 0.008 else { throw SignalError.unreadable }
            let curvature = left - 2 * center + right
            let correction = curvature == 0 ? 0 : 0.5 * (left - right) / curvature
            return (Double(bin) + correction) * rate / Double(fftSize)
        }

        func spectrogram(seconds: Double) throws -> [Double] {
            var values: [Double] = []
            values.reserveCapacity(columns * bins)
            let last = min(seconds, duration) - Double(fftSize) / rate
            guard last > 0.12 else { throw SignalError.unreadable }
            for column in 0..<columns {
                let time = min(last, 0.10 + (seconds - 0.20) * Double(column) / Double(columns - 1))
                let spectrum = EffectAudio.magnitude(try window(time))
                values.append(contentsOf: spectrum.map { min(0, max(-75, 20 * log10(max(0.00001, $0)))) })
            }
            return values
        }
    }

    static func image(_ values: [Double]) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: columns, height: bins, bitsPerComponent: 8,
                                              bytesPerRow: columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for x in 0..<columns {
            for bin in 0..<bins {
                let strength = (values[x * bins + bin] + 75) / 75
                let index = ((bins - bin - 1) * columns + x) * 4
                pixels[index] = UInt8(245 * strength)
                pixels[index + 1] = UInt8(190 * strength)
                pixels[index + 2] = UInt8(28 + 180 * sqrt(strength))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private static func magnitude(_ signal: [Double]) -> [Double] {
        var real = Array(repeating: 0.0, count: fftSize)
        var imaginary = real
        var reversed = 0
        for i in 0..<fftSize {
            if i < signal.count { real[reversed] = signal[i] * taper[i] }
            var bit = fftSize / 2
            while bit > 0 && reversed & bit != 0 {
                reversed ^= bit
                bit >>= 1
            }
            reversed ^= bit
        }
        var span = 2
        while span <= fftSize {
            let angle = -2 * Double.pi / Double(span)
            let cosine = cos(angle), sine = sin(angle)
            for base in stride(from: 0, to: fftSize, by: span) {
                var wr = 1.0, wi = 0.0
                for i in base..<(base + span / 2) {
                    let j = i + span / 2
                    let r = wr * real[j] - wi * imaginary[j]
                    let m = wr * imaginary[j] + wi * real[j]
                    real[j] = real[i] - r
                    imaginary[j] = imaginary[i] - m
                    real[i] += r
                    imaginary[i] += m
                    let next = wr * cosine - wi * sine
                    wi = wr * sine + wi * cosine
                    wr = next
                }
            }
            span *= 2
        }
        return (0..<bins).map { 4 * hypot(real[$0], imaginary[$0]) / Double(fftSize) }
    }

    private enum SignalError: Error { case unreadable }
}
