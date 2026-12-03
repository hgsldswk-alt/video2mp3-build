import AVFoundation
import CryptoKit
import Foundation

enum AudioTimeline {
    struct Clip {
        let file: URL
        let track: AudioTrackInfo
        let range: AudioRange
    }

    static func merge(_ sources: [(SourceVideo, AudioTrackInfo)], settings: ExportSettings,
                      progress: @escaping AudioEngine.Progress) async throws -> AudioResult {
        guard (2...MediaFiles.batchLimit).contains(sources.count) else { throw MediaProblem.invalidRange }
        let id = UUID()
        let folder = MediaFiles.scratch.appendingPathComponent(id.uuidString, isDirectory: true)
        try MediaFiles.fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? MediaFiles.fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent(L.t("merge.filename")).appendingPathExtension("caf")
        let clips = sources.map { Clip(file: $0.0.file, track: $0.1, range: AudioRange(start: 0, end: $0.1.length)) }
        let track = try await write(clips, to: file, speed: settings.processing.playbackRate, progress: progress)
        let identity = sources.map { "\($0.0.fingerprint):\($0.1.id)" }.joined(separator: "|")
        let fingerprint = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        let source = SourceVideo(id: id, folder: folder, file: file, bytes: 0, fingerprint: fingerprint)
        var configuration = settings
        configuration.trimStart = nil
        configuration.trimEnd = nil
        configuration.effects?.speed = 1
        return try await AudioEngine.convert(source, track: track, settings: configuration, progress: progress)
    }

    static func write(_ clips: [Clip], to url: URL, speed: Double,
                      progress: AudioEngine.Progress) async throws -> AudioTrackInfo {
        let length = clips.reduce(0.0) { $0 + $1.range.duration }
        guard length.isFinite, length > 0, speed.isFinite, speed > 0 else { throw MediaProblem.invalidRange }
        progress(.analyzing, 0)
        if speed == 1 {
            try await writePCM(clips, to: url) { progress(.analyzing, $0) }
        } else {
            let original = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? MediaFiles.fm.removeItem(at: original) }
            try await writePCM(clips, to: original) { progress(.analyzing, $0 / 2) }
            try stretch(original, to: url, speed: speed) { progress(.analyzing, 0.5 + $0 / 2) }
        }
        let rendered = try await AudioEngine.inspect(url).defaultTrack
        guard abs(rendered.length - length / speed) <= max(0.06, 2 / rendered.rate) else {
            throw MediaProblem.invalidOutput
        }
        return rendered
    }

    private static func writePCM(_ clips: [Clip], to url: URL, progress: (Double) -> Void) async throws {
        let channels = min(2, clips.map(\.track.channels).max() ?? 1)
        let rate = clips.count == 1 ? (clips.first?.track.rate ?? 48_000) : 48_000
        var pcm = AudioEngine.pcmSettings(channels: channels)
        pcm[AVSampleRateKey] = rate
        let writer = try AACEncoder(url: url, channels: channels, settings: pcm)
        if clips.count == 1, let clip = clips.first {
            _ = try await AudioEngine.stream(url: clip.file, info: clip.track, range: clip.range,
                                             measureWaveform: false, progress: progress) { samples, _ in
                try writer.write(samples)
            }
            try writer.finish()
            return
        }

        let composition = AVMutableComposition()
        let assets = clips.map { MediaFiles.localAsset($0.file) }
        var end = CMTime.zero
        for (clip, asset) in zip(clips, assets) {
            try Task.checkCancellation()
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let source = tracks.first(where: { $0.trackID == clip.track.id }),
                  let destination = composition.addMutableTrack(withMediaType: .audio,
                                                               preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MediaProblem.read }
            let start = CMTimeAdd(clip.track.start, CMTime(seconds: clip.range.start, preferredTimescale: 600_000))
            let duration = CMTime(seconds: clip.range.duration, preferredTimescale: 600_000)
            try destination.insertTimeRange(CMTimeRange(start: start, duration: duration), of: source, at: end)
            end = CMTimeAdd(end, duration)
        }
        let audioTracks = try await composition.loadTracks(withMediaType: .audio)
        let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: pcm)
        output.alwaysCopiesSampleData = false
        let reader = try AVAssetReader(asset: composition)
        guard reader.canAdd(output) else { throw MediaProblem.read }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: end)
        _ = try AudioEngine.readPCM(reader: reader, outlet: output, start: .zero, length: end.seconds,
                                    channels: channels, rate: rate, measureWaveform: false,
                                    progress: progress) { samples, _ in
            try writer.write(samples)
        }
        try writer.finish()
    }

    private static func stretch(_ input: URL, to output: URL, speed: Double, progress: (Double) -> Void) throws {
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(speed)
        timePitch.pitch = 0
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        try engine.start()
        defer {
            player.stop()
            engine.stop()
        }
        player.scheduleFile(source, at: nil, completionHandler: nil)
        player.play()

        let target = max(1, AVAudioFramePosition((Double(source.length) / speed).rounded()))
        let latency = max(0, AVAudioFramePosition((timePitch.latency * format.sampleRate).rounded()))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw MediaProblem.encode
        }
        let writer = try AVAudioFile(forWriting: output, settings: source.fileFormat.settings,
                                     commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        defer { if #available(iOS 18.0, *) { writer.close() } }
        var discarded: AVAudioFramePosition = 0
        var written: AVAudioFramePosition = 0
        var retries = 0
        var lastProgress = 0.0
        while written < target {
            try Task.checkCancellation()
            let priming = discarded < latency
            let remaining = priming ? latency - discarded : target - written
            let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(buffer.frameCapacity)))
            switch try engine.renderOffline(count, to: buffer) {
            case .success:
                guard buffer.frameLength > 0, buffer.frameLength <= count else { throw MediaProblem.encode }
                retries = 0
                if priming {
                    discarded += AVAudioFramePosition(buffer.frameLength)
                } else {
                    try writer.write(from: buffer)
                    written += AVAudioFramePosition(buffer.frameLength)
                    let fraction = Double(written) / Double(target)
                    if fraction - lastProgress >= 0.012 || written == target {
                        progress(fraction)
                        lastProgress = fraction
                    }
                }
            case .cannotDoInCurrentContext:
                retries += 1
                guard retries < 8 else { throw MediaProblem.encode }
            default:
                throw MediaProblem.encode
            }
        }
    }
}
