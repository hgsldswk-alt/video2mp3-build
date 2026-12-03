import AVFoundation

enum VideoContainer: String, CaseIterable, Identifiable {
    case mp4, mov
    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
}

enum VideoTools {
    static func previewItem(_ source: URL) async throws -> AVPlayerItem {
        let asset = MediaFiles.localAsset(source)
        guard !(try await asset.load(.hasProtectedContent)) else { throw MediaProblem.protectedSource }
        guard try await asset.load(.isPlayable),
              !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw MediaProblem.noVideo }
        return AVPlayerItem(asset: asset)
    }

    static func convert(_ source: SourceVideo, to kind: VideoContainer,
                        progress: @escaping AudioEngine.Progress) async throws -> URL {
        let asset = MediaFiles.localAsset(source.file)
        guard !(try await asset.load(.hasProtectedContent)) else { throw MediaProblem.protectedSource }
        guard !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw MediaProblem.noVideo }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(kind.fileType) else { throw MediaProblem.videoFormat }
        let folder = source.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try MediaFiles.fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = String(source.file.deletingPathExtension().lastPathComponent.prefix(56))
        let result = folder.appendingPathComponent(name).appendingPathExtension(kind.rawValue)
        do {
            session.outputURL = result
            session.outputFileType = kind.fileType
            session.shouldOptimizeForNetworkUse = false
            let monitor = Task {
                while !Task.isCancelled {
                    progress(.encoding, Double(session.progress))
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
            defer { monitor.cancel() }
            try Task.checkCancellation()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    session.exportAsynchronously { done.resume() }
                }
            } onCancel: { session.cancelExport() }
            monitor.cancel()
            try Task.checkCancellation()
            guard session.status == .completed else { throw session.error ?? MediaProblem.encode }
            progress(.checking, nil)
            _ = try MediaFiles.fileSize(result)
            let output = AVURLAsset(url: result)
            let before = try await asset.load(.duration).seconds
            let after = try await output.load(.duration).seconds
            let hadAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty
            let hasAudio = !(try await output.loadTracks(withMediaType: .audio)).isEmpty
            guard before.isFinite, after.isFinite, after > 0, abs(before - after) < 0.5,
                  !(try await output.loadTracks(withMediaType: .video)).isEmpty,
                  !hadAudio || hasAudio else { throw MediaProblem.invalidOutput }
            try Task.checkCancellation()
            return result
        } catch {
            try? MediaFiles.fm.removeItem(at: folder)
            throw error
        }
    }
}
