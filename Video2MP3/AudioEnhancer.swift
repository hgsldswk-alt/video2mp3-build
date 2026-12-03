import Foundation

struct AudioEnhancer {
    private struct Band {
        var envelope: Float = 0
        var floor: Float = 0.003
        var gain: Float = 1

        mutating func reduce(_ sample: Float, attack: Float, release: Float, learn: Float) -> Float {
            let level = abs(sample)
            envelope += (level - envelope) * (level > envelope ? attack : release)
            let quiet = min(0.035, envelope)
            floor += (quiet - floor) * (quiet < floor ? release : learn)
            let ratio = envelope / max(0.000_15, floor)
            let target = max(0.24, min(1, (ratio - 1.1) / 2))
            gain += (target - gain) * (target > gain ? attack : release)
            return sample * gain
        }
    }

    private struct Channel {
        var low: Float = 0
        var high: Float = 0
        var bass = Band()
        var mids = Band()
        var treble = Band()
    }

    private let settings: AudioEffects
    private let lowAlpha: Float
    private let highAlpha: Float
    private let voiceLowAlpha: Float
    private let voiceHighAlpha: Float
    private let attack: Float
    private let release: Float
    private let learn: Float
    private let bassGain: Float
    private let midGain: Float
    private let trebleGain: Float
    private let shape: Bool
    private var channels: [Channel]
    private var centerLow: Float = 0
    private var centerHigh: Float = 0

    init(settings: AudioEffects, rate: Double, channels: Int) {
        self.settings = settings
        self.channels = Array(repeating: Channel(), count: channels)
        lowAlpha = Float(1 - exp(-2 * .pi * 180 / rate))
        highAlpha = Float(1 - exp(-2 * .pi * 3_300 / rate))
        voiceLowAlpha = Float(1 - exp(-2 * .pi * 120 / rate))
        voiceHighAlpha = Float(1 - exp(-2 * .pi * 4_800 / rate))
        attack = Float(1 - exp(-1 / (0.004 * rate)))
        release = Float(1 - exp(-1 / (0.09 * rate)))
        learn = Float(1 - exp(-1 / (2.5 * rate)))
        bassGain = Self.gain(settings.bass)
        midGain = Self.gain(settings.mids)
        trebleGain = Self.gain(settings.treble)
        shape = settings.denoise || bassGain != 1 || midGain != 1 || trebleGain != 1
    }

    private static func gain(_ decibels: Double) -> Float {
        Float(pow(10, (decibels.isFinite ? max(-12, min(12, decibels)) : 0) / 20))
    }

    mutating func process(_ samples: inout [Float]) {
        let count = channels.count
        if settings.removeVocals && count == 2 {
            for index in stride(from: 0, to: samples.count, by: 2) {
                let center = (samples[index] + samples[index + 1]) * 0.5
                centerLow += (center - centerLow) * voiceLowAlpha
                centerHigh += (center - centerHigh) * voiceHighAlpha
                let vocalBand = (centerHigh - centerLow) * 0.98
                samples[index] -= vocalBand
                samples[index + 1] -= vocalBand
            }
        }
        guard shape else { return }
        for channel in 0..<count {
            var state = channels[channel]
            for index in stride(from: channel, to: samples.count, by: count) {
                let value = samples[index]
                state.low += (value - state.low) * lowAlpha
                state.high += (value - state.high) * highAlpha
                var low = state.low
                var mid = state.high - state.low
                var high = value - state.high
                if settings.denoise {
                    low = state.bass.reduce(low, attack: attack, release: release, learn: learn)
                    mid = state.mids.reduce(mid, attack: attack, release: release, learn: learn)
                    high = state.treble.reduce(high, attack: attack, release: release, learn: learn)
                }
                samples[index] = low * bassGain + mid * midGain + high * trebleGain
            }
            channels[channel] = state
        }
    }
}
