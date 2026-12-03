import Darwin
import Foundation

enum AudioKind: String, Codable, CaseIterable, Identifiable {
    case mp3, m4a, wav, aiff, flac, alac
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var ext: String { self == .alac ? "m4a" : rawValue }
    var lossless: Bool { [.wav, .aiff, .flac, .alac].contains(self) }
}

enum Quality: String, CaseIterable, Identifiable {
    case standard, high, original, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return L.t("quality.standard")
        case .high: return L.t("quality.high")
        case .original: return L.t("quality.original")
        case .custom: return L.t("quality.custom")
        }
    }
    var detail: String {
        switch self {
        case .standard: return L.t("quality.recommended")
        case .high: return L.t("quality.highDetail")
        case .original: return L.t("quality.originalDetail")
        case .custom: return L.t("quality.customDetail")
        }
    }
    var icon: String {
        switch self {
        case .standard: return "music.note"
        case .high: return "waveform"
        case .original: return "opticaldisc"
        case .custom: return "slider.horizontal.3"
        }
    }
}

struct AudioRange: Equatable, Codable {
    var start: Double
    var end: Double
    var duration: Double { end - start }

    static func resolve(start: Double?, end: Double?, duration: Double) throws -> Self {
        let range = Self(start: start ?? 0, end: end ?? duration)
        guard duration.isFinite, duration > 0, duration < Double(Int32.max), range.start.isFinite, range.end.isFinite,
              range.start >= 0, range.end <= duration + 0.000_001,
              min(range.end, duration) > range.start else { throw MediaProblem.invalidRange }
        return Self(start: range.start, end: min(range.end, duration))
    }

    static func seconds(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var time = 0.0
        for (index, part) in parts.enumerated() {
            let pieces = part.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(pieces.count), pieces.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
                  let number = Double(part), number.isFinite, number >= 0,
                  index == 0 || number < 60,
                  index == parts.count - 1 || pieces.count == 1 else { return nil }
            time = time * 60 + number
        }
        return time.isFinite ? time : nil
    }
}

struct Fades: Codable, Equatable {
    var fadeIn = 0.0
    var fadeOut = 0.0

    func bounded(to duration: Double) -> Self {
        guard duration.isFinite, duration > 0 else { return Self() }
        let intro = fadeIn.isFinite ? max(0, min(fadeIn, duration)) : 0
        let outro = fadeOut.isFinite ? max(0, min(fadeOut, duration)) : 0
        let scale = intro + outro > duration ? duration / (intro + outro) : 1
        return Self(fadeIn: intro * scale, fadeOut: outro * scale)
    }

    func gain(at time: Double, duration: Double) -> Double {
        let inside = max(0, min(time, duration))
        var value = 1.0
        if fadeIn > 0 { value = min(value, inside / fadeIn) }
        if fadeOut > 0 { value = min(value, (duration - inside) / fadeOut) }
        return value
    }
}

struct ExportSettings: Equatable, Codable {
    static let rates = [96, 112, 128, 160, 192, 224, 256, 320]
    var kind = AudioKind.mp3
    var bitrate = 192
    var preserveAAC = false
    var trimStart: Double?
    var trimEnd: Double?
    var fades = Fades()
    var normalize = false
    var maximumBytes: Int64?
    var effects: AudioEffects?

    static let standard = Self()
    static let original = Self(kind: .m4a, bitrate: 160, preserveAAC: true)

    var processing: AudioEffects { effects ?? AudioEffects() }
    var usesEffects: Bool { normalize || fades.fadeIn > 0 || fades.fadeOut > 0 || processing != AudioEffects() }
    var isWhole: Bool { trimStart == nil && trimEnd == nil }
    var canCopyAAC: Bool { kind == .m4a && preserveAAC && isWhole && !usesEffects && maximumBytes == nil }

    func candidateRates(seconds: Double) -> [Int] {
        let rates = Self.rates.filter { $0 <= bitrate }
        guard let maximumBytes, let lowest = rates.first else { return Array(rates.suffix(1)) }
        let budget = Double(maximumBytes) - (kind == .m4a ? 4_096 + seconds * 180 : 4_096)
        let estimated = budget * 8 / max(seconds, 0.001) / 1_000
        let allowed = rates.filter { Double($0) <= estimated }
        guard let high = allowed.last else { return [lowest] }
        let descending = Array(allowed.reversed())
        if descending.count <= 3 { return descending }
        return [high, descending[1], lowest]
    }
}

struct AudioEffects: Codable, Equatable {
    static let speeds = [0.5, 0.75, 1, 1.25, 1.5, 2.0]
    var speed = 1.0
    var denoise = false
    var removeVocals = false
    var bass = 0.0
    var mids = 0.0
    var treble = 0.0

    var playbackRate: Double { Self.speeds.contains(speed) ? speed : 1 }
}

enum PresetCode {
    static func make(_ settings: ExportSettings) -> String {
        let rate = settings.canCopyAAC ? "ORIGINAL" : String(settings.bitrate)
        return "V2MP3:\(settings.kind.label):\(rate)"
    }

    static func parse(_ text: String) -> ExportSettings? {
        guard text.utf8.count <= 64 else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "V2MP3",
              let kind = AudioKind.allCases.first(where: { $0.label == parts[1] }) else { return nil }
        if kind == .m4a, parts[2] == "ORIGINAL" { return .original }
        guard let rate = ExportSettings.rates.first(where: { String($0) == parts[2] }) else { return nil }
        return ExportSettings(kind: kind, bitrate: rate)
    }
}

enum MediaProblem: Error, LocalizedError {
    case missingSource, noVideo, noAudio, protectedSource, unavailable, invalidRange, silentOrShort
    case encode, read, invalidOutput, notEnoughSpace, tooMany, limitTooSmall(Int64)
    case invalidLink, linkDownload, linkMedia, metadataFormat, artwork, videoFormat

    var errorDescription: String? {
        switch self {
        case .missingSource: return L.t("error.missingSource")
        case .noVideo: return L.t("error.noVideo")
        case .noAudio: return L.t("error.noAudio")
        case .protectedSource: return L.t("error.protected")
        case .unavailable: return L.t("error.unavailable")
        case .invalidRange: return L.t("error.range")
        case .silentOrShort: return L.t("error.silentOrShort")
        case .encode: return L.t("error.encode")
        case .read: return L.t("error.read")
        case .invalidOutput: return L.t("error.output")
        case .notEnoughSpace: return L.t("error.space")
        case .tooMany: return L.t("error.limitCount")
        case .limitTooSmall(let bytes): return L.format("error.limitSize", L.bytes(bytes))
        case .invalidLink: return L.t("error.invalidLink")
        case .linkDownload: return L.t("error.linkDownload")
        case .linkMedia: return L.t("error.linkMedia")
        case .metadataFormat: return L.t("error.metadataFormat")
        case .artwork: return L.t("error.artwork")
        case .videoFormat: return L.t("error.videoFormat")
        }
    }

    static func reported(_ error: Error, fallback: Self) -> String {
        if let problem = error as? Self { return problem.localizedDescription }
        return (isDiskFull(error) ? Self.notEnoughSpace : fallback).localizedDescription
    }

    static func isDiskFull(_ error: Error) -> Bool {
        if let problem = error as? Self, case .notEnoughSpace = problem { return true }
        var current: NSError? = error as NSError
        for _ in 0..<8 {
            guard let cause = current else { break }
            if cause.domain == NSCocoaErrorDomain, cause.code == CocoaError.fileWriteOutOfSpace.rawValue {
                return true
            }
            if cause.domain == NSPOSIXErrorDomain, cause.code == Int(ENOSPC) {
                return true
            }
            current = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
