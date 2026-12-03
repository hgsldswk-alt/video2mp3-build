import AVFoundation
import CoreTransferable
import CryptoKit
import Foundation
import UniformTypeIdentifiers

struct SourceVideo: Identifiable, Hashable {
    let id: UUID
    let folder: URL
    let file: URL
    let bytes: Int64
    let fingerprint: String

    var name: String { file.lastPathComponent }
}

struct PhotoVideo: Transferable {
    let video: SourceVideo

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            Self(video: try MediaFiles.stage(received.file, preferredType: .movie))
        }
    }
}

struct AudioResult: Identifiable, Codable, Hashable {
    let id: UUID
    let date: Date
    let sourceName: String
    let sourceBytes: Int64
    let name: String
    let kind: AudioKind
    let bitrate: Int
    let duration: Double
    let bytes: Int64
    let copiedAAC: Bool
    let limit: Int64?
    let silent: Bool
    let downmixed: Bool
    let waveform: [Float]
    let countKey: String
    let selectedRange: AudioRange
    let trackID: Int32

    var url: URL { MediaFiles.products.appendingPathComponent(id.uuidString).appendingPathComponent(name) }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

enum MediaFiles {
    static let batchLimit = 20
    static let fm = FileManager.default
    static let seedRoot: URL? = {
        #if DEBUG
        let launch = ProcessInfo.processInfo
        if launch.arguments.contains("-seed") {
            let test = launch.environment["VIDEO2MP3_SEED_SANDBOX"].flatMap(UUID.init(uuidString:))
            return URL.temporaryDirectory.appendingPathComponent("Video2MP3-Seed", isDirectory: true)
                .appendingPathComponent((test ?? UUID()).uuidString, isDirectory: true)
        }
        #endif
        return nil
    }()
    static let support = seedRoot ?? URL.applicationSupportDirectory.appendingPathComponent("Video2MP3", isDirectory: true)
    static let products = support.appendingPathComponent("Audio", isDirectory: true)
    static let scratch = (seedRoot ?? URL.cachesDirectory).appendingPathComponent("Video2MP3-Work", isDirectory: true)
    static let handoff = (seedRoot ?? URL.documentsDirectory).appendingPathComponent("Video Inbox", isDirectory: true)

    static func localAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
    }

    static func prepare() throws {
        try fm.createDirectory(at: products, withIntermediateDirectories: true)
        var productFolder = products
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? productFolder.setResourceValues(values)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        try fm.createDirectory(at: handoff, withIntermediateDirectories: true)
    }

    static func clearTemporary() {
        try? fm.removeItem(at: scratch)
        for folder in ((try? fm.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? [])
            where folder.lastPathComponent.hasPrefix(".pending-") {
            try? fm.removeItem(at: folder)
        }
    }

    static func stage(_ input: URL, preferredType: UTType? = nil, suggestedName: String? = nil) throws -> SourceVideo {
        let id = UUID()
        let folder = scratch.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let access = input.startAccessingSecurityScopedResource()
            defer { if access { input.stopAccessingSecurityScopedResource() } }
            var coordinationError: NSError?
            var staged: Result<SourceVideo, Error>?
            NSFileCoordinator().coordinate(readingItemAt: input, options: .withoutChanges, error: &coordinationError) { readable in
                staged = Result {
                    guard try readable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw MediaProblem.missingSource
                    }
                    let cleaned = suggestedName.map { ($0 as NSString).lastPathComponent } ?? readable.lastPathComponent
                    let name = cleaned.isEmpty || cleaned.hasPrefix(".") ? "Video" : cleaned
                    var dest = folder.appendingPathComponent(name)
                    if dest.pathExtension.isEmpty {
                        let supplied = preferredType?.preferredFilenameExtension
                        let fallback = readable.pathExtension.isEmpty || readable.pathExtension == "tmp"
                            ? "mov" : readable.pathExtension
                        dest = dest.appendingPathExtension(supplied ?? fallback)
                    }
                    let bytesAndHash = try copyAndHash(readable, to: dest)
                    return SourceVideo(id: id, folder: folder, file: dest, bytes: bytesAndHash.0, fingerprint: bytesAndHash.1)
                }
            }
            if let staged { return try staged.get() }
            if let coordinationError { throw coordinationError }
            throw MediaProblem.unavailable
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private static func copyAndHash(_ source: URL, to target: URL) throws -> (Int64, String) {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard fm.createFile(atPath: target.path, contents: nil) else { throw MediaProblem.notEnoughSpace }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
            try output.write(contentsOf: data)
            bytes += Int64(data.count)
        }
        try Task.checkCancellation()
        guard bytes > 0 else { throw MediaProblem.read }
        return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func incoming() -> [URL] {
        let roots: [URL] = [handoff, URL.documentsDirectory]
        var found: [URL] = []
        for folder in roots {
            let files: [URL] = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                             options: [.skipsHiddenFiles])) ?? []
            for file in files {
                let isFile: Bool = (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                guard isFile, let type = UTType(filenameExtension: file.pathExtension), (type.conforms(to: .movie) || type.conforms(to: .audio)) else { continue }
                found.append(file)
            }
        }
        return found.sorted { (a: URL, b: URL) -> Bool in
            a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }
    }

    static func history() -> [AudioResult] {
        let folders = (try? fm.contentsOfDirectory(at: products, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("result.json")),
                  let item = try? JSONDecoder().decode(AudioResult.self, from: data),
                  folder.lastPathComponent == item.id.uuidString, fm.fileExists(atPath: item.url.path) else { return nil }
            return item
        }.sorted { $0.date > $1.date }
    }

    static func retentionMarker(for result: AudioResult) -> URL {
        result.url.deletingLastPathComponent().appendingPathComponent(".retained")
    }

    static func isRetained(_ result: AudioResult) -> Bool {
        fm.fileExists(atPath: retentionMarker(for: result).path)
    }

    static func fileSize(_ url: URL) throws -> Int64 {
        guard let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
            throw MediaProblem.invalidOutput
        }
        return Int64(bytes)
    }

    struct BatchWriteFailure: Error {
        let saved: Int
        let total: Int
        let underlying: Error
    }

    static func saveBatch(_ items: [AudioResult], to directory: URL) throws {
        let scope = directory.startAccessingSecurityScopedResource()
        defer { if scope { directory.stopAccessingSecurityScopedResource() } }
        var workError: Error?
        var done = 0
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: directory, options: .forMerging, error: &coordinatorError) { writable in
            do {
                for item in items {
                    try Task.checkCancellation()
                    let stem = item.url.deletingPathExtension().lastPathComponent
                    var index = 1
                    while true {
                        let title = index == 1 ? stem : "\(stem) (\(index))"
                        let destination = writable.appendingPathComponent(title).appendingPathExtension(item.kind.ext)
                        do {
                            try fm.copyItem(at: item.url, to: destination)
                            break
                        } catch let error as CocoaError where error.code == .fileWriteFileExists {
                            index += 1
                        }
                    }
                    done += 1
                }
            } catch {
                workError = error
            }
        }
        if let failure = workError ?? coordinatorError {
            throw BatchWriteFailure(saved: done, total: items.count, underlying: failure)
        }
    }
}
