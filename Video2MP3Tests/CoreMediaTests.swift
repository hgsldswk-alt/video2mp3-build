import AVFoundation
import UIKit
import XCTest
@testable import Video2MP3

final class CoreMediaTests: XCTestCase {
    private var folder: URL!
    private var products: [URL] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for product in products { try? FileManager.default.removeItem(at: product.deletingLastPathComponent()) }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testMergeKeepsRequestedOrderAcrossSampleRates() async throws {
        let first = try source(360, rate: 44_100, name: "first")
        let second = try source(820, rate: 48_000, name: "second")
        let a = try await AudioEngine.inspect(first.file).defaultTrack
        let b = try await AudioEngine.inspect(second.file).defaultTrack
        let result = try await AudioTimeline.merge([(second, b), (first, a)], settings: ExportSettings(kind: .wav)) { _, _ in }
        products.append(result.url)
        XCTAssertEqual(result.duration, 4, accuracy: 0.07)
        XCTAssertEqual(try frequency(result.url, from: 0.5), 820, accuracy: 15)
        XCTAssertEqual(try frequency(result.url, from: 2.5), 360, accuracy: 15)
    }

    func testVideoExportsRealMP4AndMOVIncludingSilentVideo() async throws {
        for includeAudio in [true, false] {
            let input = try await MediaFixture.video(in: folder, name: "source-\(includeAudio)", includeAudio: includeAudio)
            let staged = wrap(input)
            let info = try await AudioEngine.inspect(input, allowSilentVideo: true)
            XCTAssertTrue(info.hasVideo)
            XCTAssertEqual(!info.tracks.isEmpty, includeAudio)
            for kind in VideoContainer.allCases {
                let output = try await VideoTools.convert(staged, to: kind) { _, _ in }
                XCTAssertNotEqual(output, input)
                XCTAssertEqual(output.pathExtension, kind.rawValue)
                let asset = AVURLAsset(url: output)
                let video = try await asset.loadTracks(withMediaType: .video).first
                let formats = try await XCTUnwrap(video).load(.formatDescriptions)
                XCTAssertEqual(formats.first.map { CMFormatDescriptionGetMediaSubType($0) }, kCMVideoCodecType_H264)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                XCTAssertEqual(!audio.isEmpty, includeAudio)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: input.path))
        }
    }

    func testEffectsReduceNoiseAndCenteredVocalsAndBoostLowFrequencies() throws {
        let rate = 48_000.0
        func tone(_ frequency: Double, frames: Int, level: Double) -> [Float] {
            (0..<frames).map { Float(level * sin(2 * .pi * frequency * Double($0) / rate)) }
        }

        let quiet = tone(4_600, frames: 96_000, level: 0.018)
        var noise = quiet
        var gate = AudioEnhancer(settings: AudioEffects(denoise: true), rate: rate, channels: 1)
        gate.process(&noise)
        XCTAssertLessThan(rms(noise.suffix(4_096)), rms(quiet.suffix(4_096)) * 0.7)
        var foreground = tone(440, frames: 12_000, level: 0.25)
        let unprocessed = rms(foreground.suffix(4_096))
        gate.process(&foreground)
        XCTAssertGreaterThan(rms(foreground.suffix(4_096)), unprocessed * 0.8)

        let center = tone(1_000, frames: 12_000, level: 0.25)
        let side = tone(710, frames: 12_000, level: 0.12)
        var stereo = zip(center, side).flatMap { [$0.0 + $0.1, $0.0 - $0.1] }
        var remover = AudioEnhancer(settings: AudioEffects(removeVocals: true), rate: rate, channels: 2)
        remover.process(&stereo)
        let residualCenter = stride(from: 0, to: stereo.count, by: 2).map { (stereo[$0] + stereo[$0 + 1]) / 2 }
        let residualSide = stride(from: 0, to: stereo.count, by: 2).map { (stereo[$0] - stereo[$0 + 1]) / 2 }
        XCTAssertLessThan(rms(residualCenter.suffix(4_096)), rms(center.suffix(4_096)) * 0.35)
        XCTAssertEqual(rms(residualSide.suffix(4_096)), rms(side.suffix(4_096)), accuracy: 0.0001)

        var bass = tone(70, frames: 12_000, level: 0.1)
        let before = rms(bass.suffix(4_096))
        var equalizer = AudioEnhancer(settings: AudioEffects(bass: 6), rate: rate, channels: 1)
        equalizer.process(&bass)
        XCTAssertGreaterThan(rms(bass.suffix(4_096)), before * 1.7)
    }

    func testTagRoundTripIncludesTitleArtistAlbumAndArtwork() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        }
        let art = try AudioTags.cover(from: XCTUnwrap(image.pngData()))
        let tags = AudioTags(title: "夜の音", artist: "練習", album: "剪辑", artwork: art)
        let input = try source(440)
        let track = try await AudioEngine.inspect(input.file).defaultTrack
        for kind: AudioKind in [.mp3, .m4a, .alac] {
            let result = try await AudioEngine.convert(input, track: track, settings: ExportSettings(kind: kind), tags: tags) { _, _ in }
            products.append(result.url)
            let read = await AudioTags.read(result.url)
            XCTAssertEqual(read.title, tags.title, kind.label)
            XCTAssertEqual(read.artist, tags.artist, kind.label)
            XCTAssertEqual(read.album, tags.album, kind.label)
            let art = try XCTUnwrap(read.artwork, kind.label)
            XCTAssertNotNil(UIImage(data: art))
            XCTAssertGreaterThan(result.bytes, Int64(art.count))
        }
    }

    func testDirectHTTPSLinkImportValidatesDownloadResponse() throws {
        let allowed = try XCTUnwrap(MediaLink.parse(" https://example.com/voice.wav?token=a%2Fb \n"))
        for rejected in ["http://example.com/voice.wav", "file:///tmp/a.mov", "https://user@example.com/a.mp4", "/a.mp4"] {
            XCTAssertNil(MediaLink.parse(rejected))
        }
        func response(_ status: Int, mime: String, filename: String) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: allowed, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": mime,
                "Content-Disposition": "attachment; filename=\"\(filename)\""
            ]))
        }
        let metadata = try MediaLink.filename(response(200, mime: "audio/wav", filename: "voice.wav"))
        XCTAssertEqual(metadata.0, "voice.wav")
        XCTAssertThrowsError(try MediaLink.filename(response(403, mime: "audio/wav", filename: "voice.wav")))
        XCTAssertThrowsError(try MediaLink.filename(response(206, mime: "audio/wav", filename: "voice.wav")))
        XCTAssertThrowsError(try MediaLink.filename(response(200, mime: "text/html", filename: "video.mp4")))
        XCTAssertThrowsError(try MediaLink.filename(response(200, mime: "application/vnd.apple.mpegurl", filename: "stream.m3u8")))
    }

    func testSourceVideoPreviewUsesPlayableOriginalAsset() async throws {
        let input = try await MediaFixture.video(in: folder, name: "preview")
        let item = try await VideoTools.previewItem(input)
        let asset = try XCTUnwrap(item.asset as? AVURLAsset)
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(asset.url, input)
        XCTAssertGreaterThan(duration, 3)
        XCTAssertFalse(video.isEmpty)
    }

    func testSpeedChangesExportDurationWithoutShiftingPitch() async throws {
        let input = try source(440)
        let track = try await AudioEngine.inspect(input.file).defaultTrack
        for speed in [0.5, 1.5, 2] {
            var settings = ExportSettings(kind: .wav)
            settings.effects = AudioEffects(speed: speed)
            let result = try await AudioEngine.convert(input, track: track, settings: settings) { _, _ in }
            products.append(result.url)
            XCTAssertEqual(result.duration, 2 / speed, accuracy: 0.07)
            XCTAssertEqual(try frequency(result.url, from: 0.25), 440, accuracy: 15)
        }
    }

    func testAudioOnlyInputConvertsAcrossFormatsAndCanBeReimported() async throws {
        let input = try source(440)
        let info = try await AudioEngine.inspect(input.file)
        XCTAssertFalse(info.hasVideo)
        for kind in AudioKind.allCases {
            let result = try await AudioEngine.convert(input, track: info.defaultTrack, settings: ExportSettings(kind: kind)) { _, _ in }
            products.append(result.url)
            let reopened = try await AudioEngine.inspect(result.url)
            XCTAssertFalse(reopened.hasVideo)
            XCTAssertEqual(reopened.defaultTrack.length, 2, accuracy: 0.15)
            XCTAssertEqual(result.url.pathExtension, kind.ext)
        }
    }

    private func source(_ hz: Double, rate: Double = 44_100, name: String = "tone") throws -> SourceVideo {
        let url = folder.appendingPathComponent(name).appendingPathExtension("wav")
        let writer = try AACEncoder(url: url, channels: 1, settings: AACEncoder.lossless(.wav, sampleRate: rate, channels: 1))
        let total = Int(rate * 2)
        for start in stride(from: 0, to: total, by: 4_096) {
            let samples = (start..<min(start + 4_096, total)).map { Float(0.25 * sin(2 * .pi * hz * Double($0) / rate)) }
            try writer.write(samples)
        }
        try writer.finish()
        return wrap(url)
    }

    private func wrap(_ url: URL) -> SourceVideo {
        SourceVideo(id: UUID(), folder: folder, file: url, bytes: (try? MediaFiles.fileSize(url)) ?? 0,
                    fingerprint: url.lastPathComponent)
    }

    private func frequency(_ url: URL, from seconds: Double) throws -> Double {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 4)))
        file.framePosition = AVAudioFramePosition(seconds * rate)
        try file.read(into: buffer)
        let signal = try XCTUnwrap(buffer.floatChannelData)[0]
        let length = Int(buffer.frameLength)
        let crossings = (1..<length).filter { signal[$0 - 1] <= 0 && signal[$0] > 0 }.count
        return Double(crossings) * rate / Double(length)
    }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        sqrt(samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count))
    }
}
