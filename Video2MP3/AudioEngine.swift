import AVFoundation
import AudioToolbox
import Foundation

struct AudioTrackInfo: Identifiable {
    let id: CMPersistentTrackID
    let label: String?
    let start: CMTime
    let length: Double
    let rate: Double
    let channels: Int
    let isAAC: Bool
    let enabled: Bool
}

struct VideoInfo {
    let seconds: Double
    let tracks: [AudioTrackInfo]
    let hasVideo: Bool
    var defaultTrack: AudioTrackInfo { tracks.first(where: \.enabled) ?? tracks[0] }
}

enum ExportStage: String {
    case importing, reading, analyzing, encoding, checking, retrying, adjusting
    var title: String {
        switch self {
        case .importing: return L.t("stage.importing")
        case .reading: return L.t("stage.reading")
        case .analyzing: return L.t("stage.analyzing")
        case .encoding: return L.t("stage.encoding")
        case .checking: return L.t("stage.checking")
        case .retrying: return L.t("stage.retrying")
        case .adjusting: return L.t("stage.adjusting")
        }
    }
}

enum AudioEngine {
    typealias Progress = @Sendable (ExportStage, Double?) -> Void
    private static let noProgress: Progress = { _, _ in }

    static func inspect(_ url: URL, allowSilentVideo: Bool = false) async throws -> VideoInfo {
        guard MediaFiles.fm.fileExists(atPath: url.path) else { throw MediaProblem.missingSource }
        let asset = MediaFiles.localAsset(url)
        if try await asset.load(.hasProtectedContent) { throw MediaProblem.protectedSource }
        let hasVideo = !(try await asset.loadTracks(withMediaType: .video)).isEmpty
        let times = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var found: [AudioTrackInfo] = []
        for track in tracks {
            try Task.checkCancellation()
            do {
                if let info = try await describe(track) { found.append(info) }
            } catch {
                try Task.checkCancellation()
            }
        }
        guard times.isFinite, times > 0 else { throw MediaProblem.read }
        guard !found.isEmpty || (hasVideo && allowSilentVideo) else {
            if !tracks.isEmpty { throw MediaProblem.read }
            throw hasVideo ? MediaProblem.noAudio : MediaProblem.noVideo
        }
        return VideoInfo(seconds: times, tracks: found, hasVideo: hasVideo)
    }

    private static func describe(_ track: AVAssetTrack) async throws -> AudioTrackInfo? {
        let (time, formats, language, enabled) = try await track.load(.timeRange, .formatDescriptions, .languageCode, .isEnabled)
        guard let format = formats.first,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              time.duration.seconds.isFinite, time.duration.seconds > 0, time.start.seconds.isFinite,
              stream.mSampleRate.isFinite, (8_000...192_000).contains(stream.mSampleRate),
              stream.mChannelsPerFrame > 0 else { return nil }
        let supportedAAC = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2]
        return AudioTrackInfo(id: track.trackID, label: language, start: time.start, length: time.duration.seconds,
                              rate: stream.mSampleRate, channels: Int(stream.mChannelsPerFrame),
                              isAAC: formats.allSatisfy { supportedAAC.contains(CMFormatDescriptionGetMediaSubType($0)) },
                              enabled: enabled)
    }

    static func waveform(source: URL, track: AudioTrackInfo) async throws -> [Float] {
        let range = AudioRange(start: 0, end: track.length)
        let selection = try await stream(url: source, info: track, range: range, progress: { _ in }) { _, _ in }
        return selection.peaks
    }

    static func convert(_ source: SourceVideo, track: AudioTrackInfo, settings: ExportSettings, tags: AudioTags? = nil,
                        progress: @escaping Progress) async throws -> AudioResult {
        progress(.reading, nil)
        let range = try AudioRange.resolve(start: settings.trimStart, end: settings.trimEnd, duration: track.length)
        let id = UUID()
        let base = MediaFiles.products
        let pending = base.appendingPathComponent(".pending-\(id.uuidString)", isDirectory: true)
        try MediaFiles.fm.createDirectory(at: pending, withIntermediateDirectories: true)
        defer { try? MediaFiles.fm.removeItem(at: pending) }
        let originalStem = source.file.deletingPathExtension().lastPathComponent
        let stem = String(originalStem.prefix(56))
        let output = pending.appendingPathComponent(stem.isEmpty ? "Audio" : stem).appendingPathExtension(settings.kind.ext)
        let meta = try await render(source: source.file, track: track, range: range, settings: settings,
                                    output: output, tags: tags, progress: progress)
        let key = "\(source.fingerprint):\(track.id):\(Int64((range.start * 1_000_000).rounded())):\(Int64((range.end * 1_000_000).rounded()))"
        let result = AudioResult(id: id, date: .now, sourceName: source.name, sourceBytes: source.bytes,
                                 name: output.lastPathComponent, kind: settings.kind, bitrate: meta.bitrate,
                                 duration: meta.duration, bytes: meta.bytes, copiedAAC: meta.copied,
                                 limit: settings.maximumBytes, silent: meta.meter.largest < 0.000_001,
                                 downmixed: track.channels > 2 && !meta.copied,
                                 waveform: meta.meter.peaks, countKey: key, selectedRange: range, trackID: track.id)
        try JSONEncoder().encode(result).write(to: pending.appendingPathComponent("result.json"), options: .atomic)
        try Task.checkCancellation()
        try MediaFiles.fm.moveItem(at: pending, to: base.appendingPathComponent(id.uuidString))
        return result
    }

    static func preview(_ source: SourceVideo, track: AudioTrackInfo, settings: ExportSettings, tags: AudioTags? = nil,
                        durationLimit: Double? = nil) async throws -> URL {
        var range = try AudioRange.resolve(start: settings.trimStart, end: settings.trimEnd, duration: track.length)
        if let durationLimit { range.end = min(range.end, range.start + durationLimit) }
        let output = source.folder.appendingPathComponent("Preview-\(UUID().uuidString).\(settings.kind.ext)")
        do {
            _ = try await render(source: source.file, track: track, range: range, settings: settings,
                                 output: output, tags: tags, verifyWaveform: false, progress: noProgress)
            try Task.checkCancellation()
            return output
        } catch {
            try? MediaFiles.fm.removeItem(at: output)
            throw error
        }
    }

    static func ringtone(from result: AudioResult) async throws -> URL {
        let asset = AVURLAsset(url: result.url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let info = try await describe(track) else { throw MediaProblem.missingSource }
        let folder = MediaFiles.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try MediaFiles.fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let output = folder.appendingPathComponent(result.url.deletingPathExtension().lastPathComponent + "-ringtone.m4a")
        let settings = ExportSettings(kind: .m4a, bitrate: 160)
        do {
            let limit = min(info.length, 30)
            var range = AudioRange(start: 0, end: limit)
            var converted = try await render(source: result.url, track: info, range: range, settings: settings,
                                             output: output, verifyWaveform: false, progress: noProgress)
            if converted.duration > 30 {
                try MediaFiles.fm.removeItem(at: output)
                range.end = limit - max(0.08, 3_072 / info.rate)
                converted = try await render(source: result.url, track: info, range: range, settings: settings,
                                             output: output, verifyWaveform: false, progress: noProgress)
            }
            try Task.checkCancellation()
            guard converted.duration <= 30 else { throw MediaProblem.invalidOutput }
            return output
        } catch {
            try? MediaFiles.fm.removeItem(at: folder)
            throw error
        }
    }

    private struct Rendered {
        let bytes: Int64
        let duration: Double
        let bitrate: Int
        let copied: Bool
        let meter: WaveformMeter
        let truePeak: Double?
    }

    private static func render(source: URL, track: AudioTrackInfo, range: AudioRange, settings: ExportSettings,
                               output: URL, tags: AudioTags? = nil, verifyWaveform: Bool = true,
                               progress: @escaping Progress) async throws -> Rendered {
        if tags?.isEmpty == false && !AudioTags.supports(settings.kind) { throw MediaProblem.metadataFormat }
        if settings.processing.playbackRate != 1 {
            let pcm = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".caf")
            defer { try? MediaFiles.fm.removeItem(at: pcm) }
            var adjusted = settings
            adjusted.effects?.speed = 1
            let clip = AudioTimeline.Clip(file: source, track: track, range: range)
            let stretched = try await AudioTimeline.write([clip], to: pcm, speed: settings.processing.playbackRate, progress: progress)
            let whole = AudioRange(start: 0, end: stretched.length)
            return try await render(source: pcm, track: stretched, range: whole, settings: adjusted,
                                    output: output, tags: tags, verifyWaveform: verifyWaveform, progress: progress)
        }
        if settings.canCopyAAC && track.isAAC && range.start == 0 && range.end == track.length {
            do {
                do {
                    if tags != nil { try await copyAudioPackets(source, track: track, output: output, tags: tags, progress: progress) }
                    else { try await copyAAC(source, track: track, output: output, progress: progress) }
                } catch {
                    try Task.checkCancellation()
                    if MediaProblem.isDiskFull(error) { throw error }
                    try? MediaFiles.fm.removeItem(at: output)
                    guard tags == nil else { throw error }
                    try await copyAudioPackets(source, track: track, output: output, tags: nil, progress: progress)
                }
                return try await check(output, expected: range.duration, copied: true,
                                       verifyWaveform: verifyWaveform, progress: progress)
            } catch {
                try? MediaFiles.fm.removeItem(at: output)
                try Task.checkCancellation()
                if MediaProblem.isDiskFull(error) { throw MediaProblem.notEnoughSpace }
            }
        }

        var gain = 1.0
        if settings.normalize {
            progress(.analyzing, 0)
            let channels = min(2, track.channels)
            var loudness = LoudnessMeter(rate: track.rate, channels: channels)
            var peak = PeakMeter(channels: channels)
            var enhancer = AudioEnhancer(settings: settings.processing, rate: track.rate, channels: channels)
            let fades = settings.fades.bounded(to: range.duration)
            _ = try await stream(url: source, info: track, range: range,
                                 measureWaveform: false, progress: { progress(.analyzing, $0) }) { samples, offset in
                enhancer.process(&samples)
                apply(&samples, channels: channels, rate: track.rate, offset: offset,
                      seconds: range.duration, fades: fades, gain: 1)
                loudness.consume(samples)
                peak.consume(samples)
            }
            peak.finish()
            guard let level = loudness.integrated(), peak.peak > 0 else { throw MediaProblem.silentOrShort }
            gain = min(pow(10, (-16 - level) / 20), pow(10, -2.0 / 20) / peak.peak)
        }

        var smallest: Int64?
        for (attempt, rate) in settings.candidateRates(seconds: range.duration).enumerated() {
            if attempt > 0 { progress(.retrying, nil) }
            try Task.checkCancellation()
            try await encode(source, info: track, range: range, settings: settings, rate: rate,
                             gain: gain, output: output, tags: tags, progress: progress)
            let bytes = try MediaFiles.fileSize(output)
            if let limit = settings.maximumBytes, bytes > limit {
                smallest = min(smallest ?? bytes, bytes)
                try MediaFiles.fm.removeItem(at: output)
                continue
            }
            var result = try await check(output, expected: range.duration, copied: false,
                                         verifyWaveform: verifyWaveform, checkPeak: settings.normalize, progress: progress)
            let ceiling = pow(10.0, -1.0 / 20)
            if let peak = result.truePeak, peak > ceiling {
                gain *= pow(10.0, -1.4 / 20) / peak
                try MediaFiles.fm.removeItem(at: output)
                progress(.adjusting, nil)
                try await encode(source, info: track, range: range, settings: settings, rate: rate,
                                 gain: gain, output: output, tags: tags, progress: progress)
                result = try await check(output, expected: range.duration, copied: false,
                                         verifyWaveform: verifyWaveform, checkPeak: true, progress: progress)
                guard let corrected = result.truePeak, corrected <= ceiling else { throw MediaProblem.invalidOutput }
                if let limit = settings.maximumBytes, result.bytes > limit {
                    smallest = min(smallest ?? result.bytes, result.bytes)
                    try MediaFiles.fm.removeItem(at: output)
                    continue
                }
            }
            return result
        }
        if let smallest { throw MediaProblem.limitTooSmall(smallest) }
        throw MediaProblem.encode
    }

    private static func copyAAC(_ source: URL, track info: AudioTrackInfo, output: URL,
                                progress: @escaping Progress) async throws {
        let asset = MediaFiles.localAsset(source)
        guard let track = (try await asset.loadTracks(withMediaType: .audio)).first(where: { $0.trackID == info.id }) else { throw MediaProblem.noAudio }
        let composition = AVMutableComposition()
        guard let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MediaProblem.encode }
        try audio.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(.m4a) else { throw MediaProblem.encode }
        session.outputURL = output
        session.outputFileType = .m4a
        progress(.encoding, 0)
        let monitoring = Task {
            while !Task.isCancelled {
                progress(.encoding, Double(session.progress))
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
        defer { monitoring.cancel() }
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { done.resume() }
            }
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? MediaProblem.encode }
    }

    private static func copyAudioPackets(_ source: URL, track info: AudioTrackInfo, output: URL, tags: AudioTags?,
                                       progress: @escaping Progress) async throws {
        let asset = MediaFiles.localAsset(source)
        guard let track = (try await asset.loadTracks(withMediaType: .audio)).first(where: { $0.trackID == info.id }),
              let format = try await track.load(.formatDescriptions).first else { throw MediaProblem.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let packets = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(packets) else { throw MediaProblem.read }
        packets.alwaysCopiesSampleData = false
        reader.add(packets)
        reader.timeRange = try await track.load(.timeRange)
        let writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
        if let tags { writer.metadata = tags.mp4Items }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        guard writer.canAdd(input) else { throw MediaProblem.encode }
        writer.add(input)
        guard reader.startReading() else { throw reader.error ?? MediaProblem.read }
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard writer.startWriting() else { throw writer.error ?? MediaProblem.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: info.start)
        progress(.encoding, 0)
        var lastProgress = 0.0
        while let sample = packets.copyNextSampleBuffer() {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? MediaProblem.encode }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard input.append(sample) else { throw writer.error ?? MediaProblem.encode }
            let elapsed = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), info.start).seconds
            let fraction = max(0, min(1, elapsed / info.length))
            if fraction - lastProgress >= 0.012 {
                progress(.encoding, fraction)
                lastProgress = fraction
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? MediaProblem.read }
        input.markAsFinished()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                writer.finishWriting { done.resume() }
            }
        } onCancel: {
            writer.cancelWriting()
        }
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? MediaProblem.encode }
        progress(.encoding, 1)
    }

    private static func encode(_ source: URL, info: AudioTrackInfo, range: AudioRange, settings: ExportSettings,
                               rate: Int, gain: Double, output: URL, tags: AudioTags?, progress: @escaping Progress) async throws {
        let channels = min(2, info.channels)
        let tagMP4 = tags?.isEmpty == false && (settings.kind == .m4a || settings.kind == .alac)
        let encoded = tagMP4 ? output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a") : output
        defer { if tagMP4 { try? MediaFiles.fm.removeItem(at: encoded) } }
        let writer: any StreamEncoder
        switch settings.kind {
        case .mp3: writer = try MP3Encoder(url: encoded, sampleRate: info.rate, channels: channels, bitrate: rate, tags: tags)
        case .m4a: writer = try AACEncoder(url: encoded, sampleRate: info.rate, channels: channels, bitrate: rate)
        case .wav, .aiff, .flac, .alac:
            writer = try AACEncoder(url: encoded, channels: channels,
                                    settings: AACEncoder.lossless(settings.kind, sampleRate: info.rate, channels: channels))
        }
        let fades = settings.fades.bounded(to: range.duration)
        var enhancer = AudioEnhancer(settings: settings.processing, rate: info.rate, channels: channels)
        progress(.encoding, 0)
        _ = try await stream(url: source, info: info, range: range, measureWaveform: false,
                             progress: { progress(.encoding, $0) }) { samples, offset in
            enhancer.process(&samples)
            apply(&samples, channels: channels, rate: info.rate, offset: offset,
                  seconds: range.duration, fades: fades, gain: gain)
            try writer.write(samples)
        }
        try writer.finish()
        if tagMP4, let tags {
            let audio = try await inspect(encoded).defaultTrack
            try await copyAudioPackets(encoded, track: audio, output: output, tags: tags, progress: progress)
        }
    }

    private static func apply(_ samples: inout [Float], channels: Int, rate: Double, offset: Double,
                              seconds: Double, fades: Fades, gain: Double) {
        guard gain != 1 || fades != Fades() else { return }
        for index in stride(from: 0, to: samples.count, by: channels) {
            let time = offset + Double(index / channels) / rate
            let multiplier = Float(gain * fades.gain(at: time, duration: seconds))
            for channel in 0..<channels { samples[index + channel] *= multiplier }
        }
    }

    private static func check(_ output: URL, expected: Double, copied: Bool, verifyWaveform: Bool,
                              checkPeak: Bool = false, progress: @escaping Progress) async throws -> Rendered {
        progress(.checking, nil)
        let bytes = try MediaFiles.fileSize(output)
        let asset = AVURLAsset(url: output)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let info = try await describe(track),
              abs(info.length - expected) <= max(0.22, min(0.75, expected * 0.03)) else { throw MediaProblem.invalidOutput }
        let (dataRate, formats) = try await track.load(.estimatedDataRate, .formatDescriptions)
        let bitrate: Int
        if output.pathExtension == "mp3" {
            guard formats.contains(where: { CMFormatDescriptionGetMediaSubType($0) == kAudioFormatMPEGLayer3 }),
                  let rate = try MP3Encoder.readBitrate(output) else { throw MediaProblem.invalidOutput }
            bitrate = rate
        } else {
            let lossless: [AudioFormatID] = [kAudioFormatLinearPCM, kAudioFormatFLAC, kAudioFormatAppleLossless]
            guard info.isAAC || formats.contains(where: { lossless.contains(CMFormatDescriptionGetMediaSubType($0)) })
            else { throw MediaProblem.invalidOutput }
            let measured = dataRate.isFinite && dataRate > 0 ? Double(dataRate) / 1_000 : Double(bytes) * 0.008 / info.length
            guard measured.isFinite, measured < Double(Int32.max) else { throw MediaProblem.invalidOutput }
            bitrate = max(1, Int(measured.rounded()))
        }
        let meter: WaveformMeter
        var peak = checkPeak ? PeakMeter(channels: min(2, info.channels)) : nil
        if verifyWaveform || checkPeak {
            meter = try await stream(url: output, info: info, range: AudioRange(start: 0, end: info.length),
                                     measureWaveform: verifyWaveform,
                                     progress: { progress(.checking, $0) }) { samples, _ in
                peak?.consume(samples)
            }
            peak?.finish()
        } else {
            meter = WaveformMeter(seconds: info.length)
        }
        return Rendered(bytes: bytes, duration: info.length, bitrate: bitrate, copied: copied, meter: meter,
                        truePeak: peak?.peak)
    }

    static func stream(url: URL, info: AudioTrackInfo, range: AudioRange, measureWaveform: Bool = true,
                               progress: (Double) -> Void,
                               consume: (inout [Float], Double) throws -> Void) async throws -> WaveformMeter {
        let asset = MediaFiles.localAsset(url)
        guard let track = (try await asset.loadTracks(withMediaType: .audio)).first(where: { $0.trackID == info.id }) else { throw MediaProblem.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let channels = min(2, info.channels)
        let outlet = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings(channels: channels))
        guard reader.canAdd(outlet) else { throw MediaProblem.read }
        outlet.alwaysCopiesSampleData = false
        reader.add(outlet)
        let start = CMTimeAdd(info.start, CMTime(seconds: range.start, preferredTimescale: 600_000))
        reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: range.duration, preferredTimescale: 600_000))
        return try readPCM(reader: reader, outlet: outlet, start: start, length: range.duration,
                           channels: channels, rate: info.rate, measureWaveform: measureWaveform,
                           progress: progress, consume: consume)
    }

    static func pcmSettings(channels: Int) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: channels
        ]
    }

    static func readPCM(reader: AVAssetReader, outlet: AVAssetReaderOutput, start: CMTime, length: Double,
                        channels: Int, rate: Double, measureWaveform: Bool, progress: (Double) -> Void,
                        consume: (inout [Float], Double) throws -> Void) throws -> WaveformMeter {
        guard reader.startReading() else { throw reader.error ?? MediaProblem.read }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var meter = WaveformMeter(seconds: length)
        var frames = 0
        var lastProgress = -1.0
        while true {
            try Task.checkCancellation()
            guard let next = outlet.copyNextSampleBuffer() else { break }
            try autoreleasepool {
                guard let format = CMSampleBufferGetFormatDescription(next),
                      let pcm = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                      Int(pcm.mChannelsPerFrame) == channels,
                      abs(pcm.mSampleRate - rate) < 1,
                      let data = CMSampleBufferGetDataBuffer(next) else { throw MediaProblem.read }
                let sampleFrames = CMSampleBufferGetNumSamples(next)
                let time = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(next), start).seconds
                guard time.isFinite, abs(time) < Double(Int32.max) else { throw MediaProblem.read }
                let first = max(0, min(sampleFrames, Int(ceil(-time * rate - 0.000_1))))
                let last = max(first, min(sampleFrames, Int(ceil((length - time) * rate - 0.000_1))))
                for position in stride(from: first, to: last, by: 4_096) {
                    try Task.checkCancellation()
                    let count = min(4_096, last - position) * channels
                    let offset = max(0, time + Double(position) / rate)
                    var samples = [Float](repeating: 0, count: count)
                    let status = samples.withUnsafeMutableBytes { bytes in
                        CMBlockBufferCopyDataBytes(data, atOffset: position * channels * MemoryLayout<Float>.size,
                                                   dataLength: bytes.count, destination: bytes.baseAddress!)
                    }
                    guard status == noErr else { throw MediaProblem.read }
                    for i in samples.indices where !samples[i].isFinite { samples[i] = 0 }
                    if measureWaveform { meter.consume(samples, channels: channels, rate: rate, offset: offset) }
                    try consume(&samples, offset)
                    frames += count / channels
                    let fraction = min(1, (offset + Double(count / channels) / rate) / length)
                    if fraction - lastProgress >= 0.012 {
                        lastProgress = fraction
                        progress(fraction)
                    }
                }
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed, frames > 0 else { throw reader.error ?? MediaProblem.read }
        progress(1)
        return meter
    }
}
