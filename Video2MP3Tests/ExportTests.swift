import AVFoundation
import CoreImage
import SwiftUI
import XCTest
@testable import Video2MP3

final class ExportTests: XCTestCase {
    func testCodesAndRates() {
        XCTAssertEqual(PresetCode.parse("V2MP3:MP3:192"), .standard)
        XCTAssertEqual(PresetCode.parse(" V2MP3:M4A:ORIGINAL\n"), .original)
        for kind in AudioKind.allCases {
            for rate in ExportSettings.rates {
                let settings = ExportSettings(kind: kind, bitrate: rate)
                XCTAssertEqual(PresetCode.parse(PresetCode.make(settings)), settings)
            }
        }
        for code in ["V2MP3:MP3:95", "V2MP3:MP3:321", "V2MP3:MP3:101", "V2MP3:MP3:ORIGINAL",
                     "V2MP3:M4A:NaN", "V2MP3:OGG:192", "V2MP3:MP3:+192", "V2MP3:MP3:0192", "v2mp3:MP3:192",
                     "V2MP3:MP3:", "V2MP3:MP3:192:160", String(repeating: " ", count: 65) + "V2MP3:MP3:192"] {
            XCTAssertNil(PresetCode.parse(code), code)
        }
    }

    func testLosslessKindsWriteReadableFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rate = 44_100.0
        let samples = (0..<Int(rate)).flatMap { i -> [Float] in
            let v = Float(sin(Double(i) * 2 * .pi * 440 / rate)) * 0.5
            return [v, v]
        }
        let expected: [AudioKind: AudioFormatID] = [.wav: kAudioFormatLinearPCM, .aiff: kAudioFormatLinearPCM,
                                                    .flac: kAudioFormatFLAC, .alac: kAudioFormatAppleLossless]
        for kind in AudioKind.allCases where kind.lossless {
            XCTAssertTrue(kind.lossless)
            let url = folder.appendingPathComponent("tone-\(kind.rawValue).\(kind.ext)")
            let writer = try AACEncoder(url: url, channels: 2,
                                        settings: AACEncoder.lossless(kind, sampleRate: rate, channels: 2))
            for start in stride(from: 0, to: samples.count, by: 8_192) {
                try writer.write(Array(samples[start..<min(samples.count, start + 8_192)]))
            }
            try writer.finish()
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 1, accuracy: 0.05, "\(kind)")
            XCTAssertEqual(file.fileFormat.streamDescription.pointee.mFormatID, expected[kind], "\(kind)")
        }
        XCTAssertEqual(AudioKind.alac.ext, "m4a")
        XCTAssertFalse(AudioKind.mp3.lossless)
    }

    func testTrimmingAndFadeBoundaries() throws {
        XCTAssertEqual(AudioRange.seconds("01:02:03.125"), 3723.125)
        XCTAssertEqual(AudioRange.seconds("02:09,25"), 129.25)
        XCTAssertEqual(AudioRange.seconds("4.200"), 4.2)
        for text in ["-2", "00:60", "1::1", "1.5:2", ".5", "123e2", "NaN"] {
            XCTAssertNil(AudioRange.seconds(text))
        }
        XCTAssertEqual(try AudioRange.resolve(start: 0.5, end: 2.5, duration: 4), AudioRange(start: 0.5, end: 2.5))
        XCTAssertThrowsError(try AudioRange.resolve(start: 2, end: 2, duration: 4))
        XCTAssertThrowsError(try AudioRange.resolve(start: 0, end: 4.2, duration: 4))
        XCTAssertThrowsError(try AudioRange.resolve(start: .nan, end: 4, duration: 4))
        let fades = Fades(fadeIn: 2, fadeOut: 2).bounded(to: 1)
        XCTAssertEqual(fades, Fades(fadeIn: 0.5, fadeOut: 0.5))
        XCTAssertEqual(fades.gain(at: 0, duration: 1), 0)
        XCTAssertEqual(fades.gain(at: 0.25, duration: 1), 0.5)
        XCTAssertEqual(fades.gain(at: 0.50, duration: 1), 1)
        XCTAssertEqual(fades.gain(at: 0.75, duration: 1), 0.5)
        XCTAssertEqual(fades.gain(at: 1, duration: 1), 0)
        XCTAssertEqual(Fades(fadeIn: -.infinity, fadeOut: .nan).bounded(to: 3), Fades())
    }

    func testBitrateFallbackUsesHighestFeasibleAndKeepsLowestAttempt() {
        let settings = ExportSettings(bitrate: 320, maximumBytes: 5_000_000)
        XCTAssertEqual(settings.candidateRates(seconds: 300), [128, 112, 96])
        XCTAssertEqual(settings.candidateRates(seconds: 7_200), [96])
        XCTAssertEqual(settings.candidateRates(seconds: 3), [320, 256, 96])
        XCTAssertEqual(ExportSettings.standard.candidateRates(seconds: 60), [192])
        XCTAssertTrue(ExportSettings.original.canCopyAAC)
        var effects = ExportSettings.original
        effects.fades.fadeOut = 1
        XCTAssertFalse(effects.canCopyAAC)
    }

    func testEachMilestoneAndEachVersionTriggersOnce() throws {
        var state = UsageProgress()
        let reached = (1...100).compactMap { state.recordExport(key: "unique-\($0)") }
        XCTAssertEqual(reached, [10, 50, 100])
        for i in 1...100 { XCTAssertNil(state.recordExport(key: "unique-\(i)")) }
        XCTAssertEqual(state.counted.count, 100)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        for day in [12, 12, 13] {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: day)))
            state.recordUse(on: date, calendar: calendar)
        }
        XCTAssertFalse(state.canRequest(version: "1.0"))
        state.recordUse(on: try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 14))),
                        calendar: calendar)
        XCTAssertTrue(state.canRequest(version: "1.0"))
        state.markRequested(version: "1.0")
        XCTAssertFalse(state.canRequest(version: "1.0"))
        XCTAssertTrue(state.canRequest(version: "1.1"))
        let decoded = try JSONDecoder().decode(UsageProgress.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.reached, Set([10, 50, 100]))
        XCTAssertFalse(decoded.canRequest(version: "1.0"))
    }

    func testLoudnessAndPeakForKnownSignals() throws {
        let rate = 44_100.0
        let tone = (0..<4_410).map { Float(sin(2 * .pi * 1_000 * Double($0) / rate) * 0.1) }
        var quiet = LoudnessMeter(rate: rate, channels: 1)
        var louder = LoudnessMeter(rate: rate, channels: 1)
        for _ in 0..<8 {
            quiet.consume(tone)
            louder.consume(tone.map { $0 * 2 })
        }
        let quietLevel = try XCTUnwrap(quiet.integrated())
        let louderLevel = try XCTUnwrap(louder.integrated())
        XCTAssertEqual(louderLevel - quietLevel, 6.02, accuracy: 0.1)
        var peak = PeakMeter(channels: 1)
        peak.consume(tone)
        peak.finish()
        XCTAssertEqual(peak.peak, 0.1, accuracy: 0.01)
        var silence = LoudnessMeter(rate: rate, channels: 1)
        silence.consume([Float](repeating: 0, count: Int(rate)))
        XCTAssertNil(silence.integrated())
    }

    func testVideoWithoutAudioReturnsExplicitError() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let video = try await MediaFixture.video(in: base, name: "Silent", includeAudio: false)
        do {
            _ = try await AudioEngine.inspect(video)
            XCTFail("Expected the no-audio-track error")
        } catch MediaProblem.noAudio {
            XCTAssertTrue(FileManager.default.fileExists(atPath: video.path))
        }
    }

    func testProducesPlayableMP3AndM4AWithRealSize() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try MediaFiles.prepare()
        let video = try await MediaFixture.video(in: base, name: "Test")
        let source = try MediaFiles.stage(video)
        defer { try? MediaFiles.fm.removeItem(at: source.folder) }
        let info = try await AudioEngine.inspect(source.file)
        if info.defaultTrack.isAAC {
            let original = try await AudioEngine.convert(source, track: info.defaultTrack, settings: .original) { _, _ in }
            defer { try? MediaFiles.fm.removeItem(at: original.url.deletingLastPathComponent()) }
            XCTAssertTrue(original.copiedAAC)
        }
        for kind in AudioKind.allCases {
            let config = ExportSettings(kind: kind, bitrate: kind == .mp3 ? 192 : 128, trimStart: 0.5,
                                        trimEnd: 2.5, fades: Fades(fadeIn: 0.25, fadeOut: 0.25),
                                        maximumBytes: kind.lossless ? nil : 100_000)
            let item = try await AudioEngine.convert(source, track: info.defaultTrack, settings: config) { _, _ in }
            defer { try? MediaFiles.fm.removeItem(at: item.url.deletingLastPathComponent()) }
            XCTAssertEqual(item.kind, kind)
            XCTAssertEqual(item.duration, 2, accuracy: 0.16)
            XCTAssertEqual(item.bytes, try MediaFiles.fileSize(item.url))
            if !kind.lossless { XCTAssertLessThanOrEqual(item.bytes, 100_000) }
            XCTAssertGreaterThan(item.waveform.max() ?? 0, 0.05)
            let player = try AVAudioPlayer(contentsOf: item.url)
            XCTAssertTrue(player.prepareToPlay())
        }
        do {
            _ = try await AudioEngine.convert(source, track: info.defaultTrack,
                                             settings: ExportSettings(maximumBytes: 1_000)) { _, _ in }
            XCTFail("An infeasible cap must not commit a result")
        } catch MediaProblem.limitTooSmall(let smallest) {
            XCTAssertGreaterThan(smallest, 1_000)
        }
        XCTAssertTrue(MediaFiles.fm.fileExists(atPath: video.path))
    }

    @MainActor
    func testShareCardDimensionsAndQRCode() throws {
        XCTAssertNil(StoreAddress.url(appID: "__APP_STORE_ID__"))
        let url = try XCTUnwrap(StoreAddress.url(appID: "1234567890"))
        let renderer = ImageRenderer(content: ShareArtwork(milestone: 10, storeURL: url))
        renderer.scale = 3
        let card = try XCTUnwrap(renderer.uiImage?.cgImage)
        XCTAssertEqual(card.width, 1080)
        XCTAssertEqual(card.height, 1440)
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let code = detector.features(in: CIImage(cgImage: card)).first as? CIQRCodeFeature
        XCTAssertEqual(code?.messageString, url.absoluteString)
    }
}
