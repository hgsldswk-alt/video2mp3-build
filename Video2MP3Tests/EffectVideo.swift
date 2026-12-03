import AVFoundation
import CoreVideo
import UIKit
import XCTest

enum EffectVideo: String, CaseIterable {
    case lowLight = "low-light-noise"
    case pan = "fast-texture-pan"
    case portrait = "portrait-1080x1920"
    case highRate = "60-fps"
    case text = "fine-text"
    case long = "61-second-video"

    var width: Int { self == .portrait ? 1080 : (self == .long ? 320 : 640) }
    var height: Int { self == .portrait ? 1920 : (self == .long ? 240 : 480) }
    var fps: Int32 { self == .highRate ? 60 : 30 }
    var seconds: Int { self == .long ? 61 : 4 }
    var inspectionTime: CMTime { CMTime(seconds: self == .long ? 59.5 : 1.5, preferredTimescale: 600) }

    func write(_ url: URL) async throws {
        do {
            try await writeOnce(url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            try await writeOnce(url)
        }
    }

    private func writeOnce(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: self == .portrait ? 18_000_000 : 6_000_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ])
        guard writer.canAdd(input) else { throw FixtureFailure.writer }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? FixtureFailure.writer }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        let pattern = try texture()
        let lettering = try makeLettering()
        for index in 0..<(seconds * Int(fps)) {
            let start = Date()
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing, Date().timeIntervalSince(start) < 60 else {
                    throw writer.error ?? FixtureFailure.writer
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            try autoreleasepool {
                var storage: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &storage) == kCVReturnSuccess,
                      let buffer = storage else { throw FixtureFailure.buffer }
                try draw(index, into: buffer, pattern: pattern, lettering: lettering)
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: fps)) else {
                    throw writer.error ?? FixtureFailure.writer
                }
            }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureFailure.writer }

        let asset = AVURLAsset(url: url)
        let track = try await EffectVideo.track(asset)
        let measured = try await track.load(.naturalSize)
        let measuredRate = try await track.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        guard measured == CGSize(width: width, height: height), abs(measuredRate - Float(fps)) <= 0.1,
              abs(duration.seconds - Double(seconds)) <= 0.04,
              self != .long || duration.seconds >= 60 else { throw FixtureFailure.properties }
    }

    static func track(_ asset: AVAsset) async throws -> AVAssetTrack {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        return try XCTUnwrap(tracks.first)
    }

    static func frame(_ url: URL, at time: CMTime, exact: Bool = false) async throws -> (image: CGImage, time: CMTime) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let tolerance = exact ? CMTime.zero : CMTime(value: 1, timescale: 15)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let (frame, actual) = try await generator.image(at: time)
        guard abs((actual - time).seconds) <= tolerance.seconds + 0.001 else { throw FixtureFailure.frameTime }
        return (frame, actual)
    }

    private func texture() throws -> CGImage {
        let side = 256
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                             bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 0x274FA301
        for y in 0..<side {
            for x in 0..<side {
                seed = 1_664_525 &* seed &+ 1_013_904_223
                let noise = Int(seed >> 24)
                let offset = (y * side + x) * 4
                if self == .lowLight {
                    let shade = UInt8(8 + noise / 7 + (x / 32 + y / 32) % 3 * 7)
                    pixels[offset] = shade
                    pixels[offset + 1] = shade
                    pixels[offset + 2] = shade
                } else {
                    pixels[offset] = UInt8((x * 13 + noise / 2) % 256)
                    pixels[offset + 1] = UInt8((y * 19 + noise / 3) % 256)
                    pixels[offset + 2] = UInt8((x * y + noise / 2) % 256)
                }
            }
        }
        return try XCTUnwrap(bitmap.makeImage())
    }

    private func makeLettering() throws -> CGImage? {
        guard self == .text else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: 410, height: 300), format: format).image { renderer in
            UIColor(white: 0.94, alpha: 1).setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 410, height: 300))
            for line in 0..<20 {
                let text = "Frame inspection  •  AaBbCc 0123456789  •  row \(line + 1)"
                (text as NSString).draw(at: CGPoint(x: 16, y: 12 + line * 14),
                                        withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 7 + CGFloat(line % 4),
                                                                                          weight: .regular),
                                                         .foregroundColor: UIColor.black])
            }
        }
        return try XCTUnwrap(sheet.cgImage)
    }

    private func draw(_ index: Int, into buffer: CVPixelBuffer, pattern: CGImage, lettering: CGImage?) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw FixtureFailure.buffer }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags))
        context.interpolationQuality = .none
        let speed = self == .pan ? 21 : (self == .highRate ? 7 : 2)
        let shift = index * speed % pattern.width
        for y in stride(from: 0, to: height, by: pattern.height) {
            for x in stride(from: -shift, to: width, by: pattern.width) {
                context.draw(pattern, in: CGRect(x: x, y: y, width: pattern.width, height: pattern.height))
            }
        }
        let barX = index * speed % max(1, width - 100)
        let level: CGFloat = self == .lowLight ? 0.19 : 0.84
        context.setFillColor(CGColor(gray: level, alpha: 0.85))
        context.fill(CGRect(x: barX, y: height / 3, width: 100, height: height / 3))
        if let lettering {
            context.draw(lettering, in: CGRect(x: (width - lettering.width) / 2, y: (height - lettering.height) / 2,
                                               width: lettering.width, height: lettering.height))
        }
    }

    private enum FixtureFailure: Error { case writer, buffer, properties, frameTime }
}
