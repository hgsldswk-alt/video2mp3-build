#if DEBUG
import AVFoundation
import CoreVideo
import Foundation

enum MediaFixture {
    static func video(in folder: URL, name: String, includeAudio: Bool = true) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let frames = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        let sound = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer {
            if includeAudio { try? FileManager.default.removeItem(at: frames) }
            try? FileManager.default.removeItem(at: sound)
        }
        try await writeVideo(frames)
        let output = folder.appendingPathComponent(name).appendingPathExtension("mov")
        if !includeAudio {
            try FileManager.default.moveItem(at: frames, to: output)
            return output
        }
        try writeSound(sound, pitchOffset: Double(name.utf8.reduce(0) { ($0 + Int($1)) % 37 }))
        let composition = AVMutableComposition()
        try await insert(frames, kind: .video, into: composition)
        try await insert(sound, kind: .audio, into: composition)
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw MediaProblem.encode
        }
        exporter.outputURL = output
        exporter.outputFileType = .mov
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            exporter.exportAsynchronously { done.resume() }
        }
        guard exporter.status == .completed else { throw exporter.error ?? MediaProblem.encode }
        return output
    }

    private static func insert(_ url: URL, kind: AVMediaType, into composition: AVMutableComposition) async throws {
        let asset = AVURLAsset(url: url)
        guard let input = try await asset.loadTracks(withMediaType: kind).first,
              let track = composition.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MediaProblem.read }
        try track.insertTimeRange(try await input.load(.timeRange), of: input, at: .zero)
    }

    private static func writeVideo(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 192, AVVideoHeightKey: 144
        ])
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 192, kCVPixelBufferHeightKey as String: 144,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(input) else { throw MediaProblem.encode }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaProblem.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<24 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? MediaProblem.encode }
                try await Task.sleep(for: .milliseconds(12))
            }
            var candidate: CVPixelBuffer?
            guard let pool = pixels.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &candidate) == kCVReturnSuccess,
                  let candidate else { throw MediaProblem.encode }
            fill(candidate, frame: frame)
            guard pixels.append(candidate, withPresentationTime: CMTime(value: Int64(frame), timescale: 6)) else {
                throw writer.error ?? MediaProblem.encode
            }
        }
        writer.endSession(atSourceTime: CMTime(seconds: 4, preferredTimescale: 6))
        input.markAsFinished()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finishWriting { done.resume() }
        }
        guard writer.status == .completed else { throw writer.error ?? MediaProblem.encode }
    }

    private static func fill(_ buffer: CVPixelBuffer, frame: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { return }
        let pitch = CVPixelBufferGetBytesPerRow(buffer)
        for row in 0..<144 {
            let line = address.advanced(by: row * pitch).assumingMemoryBound(to: UInt8.self)
            for column in 0..<192 {
                let pixel = column * 4
                line[pixel] = UInt8(65 + row / 2)
                line[pixel + 1] = UInt8(82 + column / 2)
                line[pixel + 2] = UInt8(26 + frame * 2)
                line[pixel + 3] = 255
            }
        }
    }

    private static func writeSound(_ url: URL, pitchOffset: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410),
              let samples = buffer.floatChannelData?[0] else { throw MediaProblem.encode }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        buffer.frameLength = 4_410
        for block in 0..<40 {
            for frame in 0..<4_410 {
                let t = Double(block * 4_410 + frame) / 44_100
                let envelope = 0.18 + 0.13 * sin(2 * .pi * 1.2 * t)
                samples[frame] = Float(envelope * sin(2 * .pi * ((block < 20 ? 440 : 523.25) + pitchOffset) * t))
            }
            try file.write(from: buffer)
        }
    }
}
#endif
