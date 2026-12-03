import AVFoundation
import Foundation

protocol StreamEncoder: AnyObject {
    func write(_ samples: [Float]) throws
    func finish() throws
}

final class MP3Encoder: StreamEncoder {
    private let encoder: OpaquePointer
    private let channels: Int
    private let handle: FileHandle
    private let firstFrameOffset: UInt64
    private var encoded = [UInt8](repeating: 0, count: 16_384)

    init(url: URL, sampleRate: Double, channels: Int, bitrate: Int, tags: AudioTags? = nil) throws {
        guard let encoder = lame_init() else { throw MediaProblem.encode }
        let tag = tags?.id3 ?? Data()
        do {
            let sampleRate = Int32(sampleRate.rounded())
            let outputRate: Int32 = [32_000, 44_100, 48_000].contains(sampleRate) ? sampleRate : 44_100
            guard lame_set_in_samplerate(encoder, sampleRate) == 0,
                  lame_set_out_samplerate(encoder, outputRate) == 0,
                  lame_set_num_channels(encoder, Int32(channels)) == 0,
                  lame_set_mode(encoder, channels == 1 ? MONO : JOINT_STEREO) == 0,
                  lame_set_brate(encoder, Int32(bitrate)) == 0,
                  lame_set_quality(encoder, 2) == 0,
                  lame_set_bWriteVbrTag(encoder, 1) == 0 else { throw MediaProblem.encode }
            lame_set_write_id3tag_automatic(encoder, 0)
            guard lame_init_params(encoder) == 0 else { throw MediaProblem.encode }
            guard MediaFiles.fm.createFile(atPath: url.path, contents: nil) else { throw MediaProblem.notEnoughSpace }
            let file = try FileHandle(forWritingTo: url)
            do { try file.write(contentsOf: tag) }
            catch { try? file.close(); throw error }
            handle = file
        } catch {
            lame_close(encoder)
            throw error
        }
        self.encoder = encoder
        self.channels = channels
        firstFrameOffset = UInt64(tag.count)
    }

    deinit {
        try? handle.close()
        lame_close(encoder)
    }

    func write(_ samples: [Float]) throws {
        let frames = Int32(samples.count / channels)
        let count = encoded.withUnsafeMutableBufferPointer { target in
            samples.withUnsafeBufferPointer { input in
                if channels == 1 {
                    return lame_encode_buffer_ieee_float(encoder, input.baseAddress, input.baseAddress,
                                                         frames, target.baseAddress, Int32(target.count))
                }
                return lame_encode_buffer_interleaved_ieee_float(encoder, input.baseAddress, frames,
                                                                 target.baseAddress, Int32(target.count))
            }
        }
        try append(Int(count))
    }

    private func append(_ count: Int) throws {
        guard count >= 0, count <= encoded.count else { throw MediaProblem.encode }
        if count > 0 { try handle.write(contentsOf: Data(encoded.prefix(count))) }
    }

    static func readBitrate(_ url: URL) throws -> Int? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        if let tag = try handle.read(upToCount: 10), tag.count == 10, tag.prefix(3) == Data("ID3".utf8) {
            let size = tag.suffix(4)
            guard size.allSatisfy({ $0 < 128 }) else { return nil }
            offset = 10 + size.reduce(UInt64(0)) { ($0 << 7) | UInt64($1) }
        }
        try handle.seek(toOffset: offset)
        guard let first = try frameHeader(handle) else { return nil }
        try handle.seek(toOffset: offset + UInt64(first.size))
        return try frameHeader(handle)?.rate
    }

    private static func frameHeader(_ handle: FileHandle) throws -> (rate: Int, size: Int)? {
        guard let header = try handle.read(upToCount: 4), header.count == 4,
              header[0] == 0xff, header[1] & 0xfe == 0xfa else { return nil }
        let index = Int(header[2] >> 4)
        let frequency = Int((header[2] >> 2) & 3)
        guard (1...14).contains(index), frequency < 3 else { return nil }
        let rates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        let rate = rates[index]
        let sampleRate = [44_100, 48_000, 32_000][frequency]
        return (rate, 144_000 * rate / sampleRate + Int((header[2] >> 1) & 1))
    }

    func finish() throws {
        let flushed = encoded.withUnsafeMutableBufferPointer { target in
            lame_encode_flush(encoder, target.baseAddress, Int32(target.count))
        }
        try append(Int(flushed))
        let tagBytes = encoded.withUnsafeMutableBufferPointer { target in
            lame_get_lametag_frame(encoder, target.baseAddress, target.count)
        }
        guard tagBytes > 0, tagBytes <= encoded.count else { throw MediaProblem.encode }
        try handle.seek(toOffset: firstFrameOffset)
        try append(tagBytes)
        try handle.close()
    }
}

final class AACEncoder: StreamEncoder {
    private var file: AVAudioFile?
    private let pcm: AVAudioPCMBuffer
    private let channels: Int

    convenience init(url: URL, sampleRate: Double, channels: Int, bitrate: Int) throws {
        try self.init(url: url, channels: channels, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitrate * 1_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ])
    }

    static func lossless(_ kind: AudioKind, sampleRate: Double, channels: Int) -> [String: Any] {
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        switch kind {
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVLinearPCMBitDepthKey] = 16
        case .alac:
            settings[AVFormatIDKey] = kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey] = 16
        default:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
            settings[AVLinearPCMIsBigEndianKey] = kind == .aiff
        }
        return settings
    }

    init(url: URL, channels: Int, settings: [String: Any]) throws {
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096)
        else { throw MediaProblem.encode }
        self.file = file
        self.pcm = pcm
        self.channels = channels
    }

    func write(_ samples: [Float]) throws {
        guard let file, let output = pcm.floatChannelData else { throw MediaProblem.encode }
        let frames = samples.count / channels
        pcm.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<channels {
            for frame in 0..<frames { output[channel][frame] = samples[frame * channels + channel] }
        }
        try file.write(from: pcm)
    }

    func finish() throws {
        if #available(iOS 18.0, *) { file?.close() }
        file = nil
    }
}
