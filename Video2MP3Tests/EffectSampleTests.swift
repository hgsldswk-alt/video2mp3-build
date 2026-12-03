import AVFoundation
import XCTest
@testable import Video2MP3

final class EffectSampleTests: XCTestCase {
    func testEffectSamples() async throws {
        var evidence = EffectEvidence()
        for (index, sample) in EffectVideo.allCases.enumerated() {
            let seconds = Double(sample.seconds)
            let maximum = Int64(seconds * 18_000) + 4_000
            let target = "MP3 ≤ \(maximum) B, duration ±0.12 s, spectrum MAE ≤ 4 dB"
            await evidence.sample(sample.rawValue, target: target, test: self) { folder, originalBytes, outputBytes in
                let picture = folder.appendingPathComponent("picture.mov")
                let pcm = folder.appendingPathComponent("reference.caf")
                let input = folder.appendingPathComponent("source.mov")
                try await sample.write(picture)
                try EffectAudio.write(pcm, seconds: seconds, frequency: { _ in Double(175 + index * 47) },
                                      gain: { 0.58 + 0.35 * sin(2 * .pi * 0.73 * $0) })
                try await Self.mux(picture: picture, pcm: pcm, seconds: seconds, to: input)
                let inputSize = try EffectEvidence.size(input)
                originalBytes = inputSize
                try MediaFiles.prepare()
                let source = try MediaFiles.stage(input)
                defer { try? FileManager.default.removeItem(at: source.folder) }
                let info = try await AudioEngine.inspect(source.file)
                let config = ExportSettings(kind: .mp3, bitrate: 192, maximumBytes: maximum)
                let result = try await AudioEngine.convert(source, track: info.defaultTrack, settings: config) { _, _ in }
                defer { try? FileManager.default.removeItem(at: result.url.deletingLastPathComponent()) }
                let size = try EffectEvidence.size(result.url)
                outputBytes = size
                let before = try EffectAudio.Signal(pcm)
                let after = try EffectAudio.Signal(result.url)
                let lhs = try before.spectrogram(seconds: seconds)
                let rhs = try after.spectrogram(seconds: seconds)
                var count = 0
                var difference = 0.0
                for (a, b) in zip(lhs, rhs) where max(a, b) >= -45 {
                    count += 1
                    difference += abs(a - b)
                }
                let error = count > 0 ? difference / Double(count) : 75
                let passed = result.kind == .mp3 && result.bytes == size && size <= maximum && size < inputSize
                    && abs(after.duration - seconds) <= 0.12 && error <= 4 && after.rate == before.rate
                return EffectResult(before: try EffectAudio.image(lhs), after: try EffectAudio.image(rhs),
                                    passed: passed, metric: "Audible spectrum MAE dB", error: error,
                                    detail: "0–1.7 kHz • \(sample.seconds) s")
            }
        }
        try evidence.finish(self)
    }

    private static func mux(picture: URL, pcm: URL, seconds: Double, to url: URL) async throws {
        let video = AVURLAsset(url: picture)
        let audio = AVURLAsset(url: pcm)
        let mix = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let videoTrack = try await EffectVideo.track(video)
        let audioTracks = try await audio.loadTracks(withMediaType: .audio)
        let audioTrack = try XCTUnwrap(audioTracks.first)
        for (track, type) in [(videoTrack, AVMediaType.video), (audioTrack, .audio)] {
            let output = try XCTUnwrap(mix.addMutableTrack(withMediaType: type,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid))
            let available = try await track.load(.timeRange)
            try output.insertTimeRange(CMTimeRangeGetIntersection(range, otherRange: available), of: track, at: .zero)
        }
        let export = try XCTUnwrap(AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough))
        export.outputURL = url
        export.outputFileType = .mov
        await export.export()
        guard export.status == .completed else { throw export.error ?? MuxError.failed }
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        let muxed = try XCTUnwrap(tracks.first)
        let formats = try await muxed.load(.formatDescriptions)
        guard formats.allSatisfy({ CMFormatDescriptionGetMediaSubType($0) == kAudioFormatLinearPCM }),
              !formats.isEmpty else { throw MuxError.notPCM }
    }

    private enum MuxError: Error { case failed, notPCM }
}
