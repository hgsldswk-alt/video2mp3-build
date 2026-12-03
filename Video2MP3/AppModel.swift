import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Route: Hashable {
    case editor, batch, result(AudioResult), history, settings, code, delivery(AudioResult)
    case ringtone(AudioResult), milestones, help, license, inbox, defaults, retained
    case link, effects, metadata, merge, sourceVideo(SourceVideo), videoConvert(SourceVideo)
}

struct ExportJob: Identifiable {
    enum State {
        case ready, working(ExportStage, Double?), failed(String), skipped, done(AudioResult)
    }
    let id: UUID
    let name: String
    let video: SourceVideo?
    let info: VideoInfo?
    var state: State

    var result: AudioResult? {
        if case .done(let item) = state { return item }
        return nil
    }

    var audioTrack: AudioTrackInfo? {
        guard let info, !info.tracks.isEmpty else { return nil }
        return info.defaultTrack
    }

    var canExportAudio: Bool { video != nil && audioTrack != nil && result == nil }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var path: [Route] = []
    @Published var quality = Quality.standard
    @Published var settings = ExportSettings.standard
    @Published var trackID: Int32?
    @Published var jobs: [ExportJob] = []
    @Published var history: [AudioResult] = []
    @Published var retained: [AudioResult] = []
    @Published var usage = UsageProgress()
    @Published var incoming: [URL] = []
    @Published var newestMilestone: Int?
    @Published var currentJob: UUID?
    @Published var importing = false
    @Published var importProgress = ""
    @Published var running = false
    @Published var message: String?
    @Published var tags: AudioTags?
    @Published var mergeStage: ExportStage?
    @Published var mergeFraction: Double?

    private var work: Task<Void, Never>?
    private var encoder: Task<AudioResult, Error>?
    private var cancelQueue = false
    private var stageToken: UUID?
    private let defaults: UserDefaults
    private let usageKey = "video2mp3.usage"
    private var cancellationReason: String?
    private var backgroundID = UIBackgroundTaskIdentifier.invalid

    init() {
        let reset = MediaFiles.seedRoot != nil
        defaults = reset ? (UserDefaults(suiteName: "video2mp3.seed") ?? .standard) : .standard
        MediaFiles.clearTemporary()
        if reset {
            try? MediaFiles.fm.removeItem(at: MediaFiles.products)
            defaults.removeObject(forKey: usageKey)
        }
        do {
            try MediaFiles.prepare()
            let all = MediaFiles.history()
            history = all.filter { !MediaFiles.isRetained($0) }
            retained = all.filter(MediaFiles.isRetained)
            if let data = defaults.data(forKey: usageKey),
               let recorded = try? JSONDecoder().decode(UsageProgress.self, from: data) { usage = recorded }
            for item in (history + retained) { _ = usage.recordExport(key: item.countKey) }
            refreshInbox()
        } catch {
            message = MediaProblem.reported(error, fallback: .unavailable)
        }
    }

    var seed: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-seed")
        #else
        return false
        #endif
    }

    var showSeedBatch: Bool { seed && !ProcessInfo.processInfo.arguments.contains("-store-shots") }
    var seedCount: Int { ProcessInfo.processInfo.arguments.contains("-seed-batch") ? 2 : 1 }

    var editor: ExportJob? { jobs.first }
    var sourceTrack: AudioTrackInfo? {
        guard let editor else { return nil }
        return editor.info?.tracks.first(where: { $0.id == trackID }) ?? editor.audioTrack
    }
    var results: [AudioResult] { jobs.compactMap(\.result) }
    var hasPending: Bool { jobs.contains(where: \.canExportAudio) }
    var mergeable: [ExportJob] { jobs.filter { $0.video != nil && $0.audioTrack != nil } }

    func select(_ chosen: Quality) {
        let processing = settings.effects
        quality = chosen
        switch chosen {
        case .standard: settings = .standard
        case .high: settings = ExportSettings(bitrate: 320)
        case .original: settings = .original
        case .custom:
            settings.preserveAAC = false
        }
        settings.effects = processing
    }

    func apply(_ imported: ExportSettings) {
        settings = imported
        if imported == .standard { quality = .standard }
        else if imported == ExportSettings(bitrate: 320) { quality = .high }
        else if imported == .original { quality = .original }
        else { quality = .custom }
    }

    func refreshInbox() { if !seed { incoming = MediaFiles.incoming() } }

    func seenDay() {
        if !seed {
            usage.recordUse()
            saveUsage()
            refreshInbox()
        }
    }

    func requestReview(version: String, systemRequest: () -> Void) {
        guard !seed, path.isEmpty, !importing, !running, message == nil,
              usage.canRequest(version: version) else { return }
        usage.markRequested(version: version)
        saveUsage()
        systemRequest()
    }

    private func saveUsage() {
        if let data = try? JSONEncoder().encode(usage) { defaults.set(data, forKey: usageKey) }
    }

    func importPhotos(_ selections: [PhotosPickerItem]) {
        beginImport(count: selections.count) { index in
            guard let item = try await selections[index].loadTransferable(type: PhotoVideo.self) else {
                throw MediaProblem.unavailable
            }
            return item.video
        }
    }

    func importFiles(_ urls: [URL]) {
        beginImport(count: urls.count, names: urls.map(\.lastPathComponent)) { index in
            try MediaFiles.stage(urls[index])
        }
    }

    func importLink(_ text: String) {
        guard let url = MediaLink.parse(text) else {
            message = MediaProblem.invalidLink.localizedDescription
            return
        }
        beginImport(count: 1, names: [L.t("link.title")]) { _ in try await MediaLink.download(url) }
    }

    func replaceJob(_ id: UUID, with url: URL) {
        guard !running, !importing, let initial = jobs.first(where: { $0.id == id }), initial.result == nil else { return }
        importing = true
        update(id, .working(.importing, nil))
        work = Task {
            defer { importing = false; work = nil }
            let job = Task.detached(priority: .userInitiated) {
                try await Self.prepareJob(stage: { _ in try MediaFiles.stage(url) }, index: 0, fallbackName: url.lastPathComponent)
            }
            do {
                let replacement = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                if let index = jobs.firstIndex(where: { $0.id == id }) {
                    if let old = jobs[index].video { try? MediaFiles.fm.removeItem(at: old.folder) }
                    jobs[index] = replacement
                }
            } catch { update(id, initial.state) }
        }
    }

    func importSeed(count: Int) {
        #if DEBUG
        guard seed else { return }
        let names = [L.t("seed.interview"), L.t("seed.lesson")]
        beginImport(count: count, names: names) { index in
            let folder = MediaFiles.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? MediaFiles.fm.removeItem(at: folder) }
            let url = try await MediaFixture.video(in: folder, name: names[index])
            return try MediaFiles.stage(url)
        }
        #endif
    }

    private func beginImport(count: Int, names: [String] = [],
                             stage: @escaping @Sendable (Int) async throws -> SourceVideo) {
        guard !running, !importing, count > 0 else { return }
        guard count <= MediaFiles.batchLimit else { message = MediaProblem.tooMany.localizedDescription; return }
        leaveWork()
        settings.trimStart = nil
        settings.trimEnd = nil
        settings.effects = nil
        tags = nil
        importing = true
        importProgress = L.format("import.count", 1, count)
        message = nil
        work = Task {
            defer {
                importing = false
                importProgress = ""
                work = nil
            }
            var loaded: [ExportJob] = []
            for index in 0..<count {
                if Task.isCancelled { break }
                importProgress = L.format("import.count", index + 1, count)
                let name = names.indices.contains(index) ? names[index] : L.format("import.video", index + 1)
                let child = Task.detached(priority: .userInitiated) {
                    try await Self.prepareJob(stage: stage, index: index, fallbackName: name)
                }
                do {
                    let item = try await withTaskCancellationHandler { try await child.value } onCancel: { child.cancel() }
                    loaded.append(item)
                } catch {
                    break
                }
            }
            if Task.isCancelled {
                for job in loaded { if let video = job.video { try? MediaFiles.fm.removeItem(at: video.folder) } }
                return
            }
            jobs = loaded
            if count == 1 {
                if let first = loaded.first, case .failed(let issue) = first.state {
                    message = issue
                    jobs = []
                } else if let job = loaded.first, let source = job.video, job.audioTrack == nil {
                    path = [.videoConvert(source)]
                } else if !loaded.isEmpty {
                    path = [.editor]
                }
            } else {
                path = [.batch]
            }
        }
    }

    private nonisolated static func prepareJob(stage: @Sendable (Int) async throws -> SourceVideo, index: Int,
                                               fallbackName: String) async throws -> ExportJob {
        var source: SourceVideo?
        do {
            let video = try await stage(index)
            source = video
            let info = try await AudioEngine.inspect(video.file, allowSilentVideo: true)
            try Task.checkCancellation()
            return ExportJob(id: video.id, name: video.name, video: video, info: info, state: .ready)
        } catch {
            if let source { try? MediaFiles.fm.removeItem(at: source.folder) }
            try Task.checkCancellation()
            return ExportJob(id: UUID(), name: source?.name ?? fallbackName, video: nil, info: nil,
                             state: .failed(MediaProblem.reported(error, fallback: .unavailable)))
        }
    }

    func export(only: UUID? = nil) {
        guard !running, !importing, hasPending else { return }
        let single = jobs.count == 1
        let gathered = jobs.filter { $0.canExportAudio && (only == nil || $0.id == only) }
        guard !gathered.isEmpty else { return }
        let configuration: ExportSettings
        if single { configuration = settings }
        else {
            var batch = settings
            batch.trimStart = nil
            batch.trimEnd = nil
            configuration = batch
        }
        guard configuration.maximumBytes != 0 else { return }
        let selected = single ? sourceTrack : nil
        let tags = single ? self.tags : nil
        message = nil
        running = true
        cancelQueue = false
        work = Task {
            defer {
                running = false
                currentJob = nil
                stageToken = nil
                work = nil
                endBackgroundTask()
                if path.isEmpty { leaveWork() }
            }
            for job in gathered {
                if cancelQueue || Task.isCancelled { break }
                guard let source = job.video, let track = selected ?? job.audioTrack else { continue }
                currentJob = job.id
                let token = UUID()
                stageToken = token
                cancellationReason = nil
                update(job.id, .working(.reading, nil))
                let callback: AudioEngine.Progress = { [weak self] stage, progress in
                    Task { @MainActor in
                        guard self?.stageToken == token else { return }
                        self?.update(job.id, .working(stage, progress))
                    }
                }
                let child = Task.detached(priority: .userInitiated) {
                    try await AudioEngine.convert(source, track: track, settings: configuration, tags: tags, progress: callback)
                }
                encoder = child
                do {
                    let result = try await withTaskCancellationHandler { try await child.value } onCancel: { child.cancel() }
                    stageToken = nil
                    update(job.id, .done(result))
                    record(result)
                    if single && !path.isEmpty { path = [.result(result)] }
                } catch is CancellationError {
                    stageToken = nil
                    if let cancellationReason {
                        update(job.id, .failed(cancellationReason))
                        if single { message = cancellationReason }
                    } else {
                        update(job.id, .skipped)
                    }
                } catch {
                    stageToken = nil
                    let reason = MediaProblem.reported(error, fallback: .encode)
                    update(job.id, .failed(reason))
                    if single { message = reason }
                }
                encoder = nil
            }
        }
    }

    func merge(_ order: [UUID]) {
        guard !running, !importing, settings.maximumBytes != 0 else { return }
        let parts = order.compactMap { id -> (SourceVideo, AudioTrackInfo)? in
            guard let job = jobs.first(where: { $0.id == id }), let source = job.video, let track = job.audioTrack else {
                return nil
            }
            return (source, track)
        }
        guard parts.count == order.count, Set(order).count == order.count, parts.count >= 2 else { return }
        let configuration = settings
        let token = UUID()
        stageToken = token
        message = nil
        cancellationReason = nil
        running = true
        mergeStage = .analyzing
        mergeFraction = nil
        let callback: AudioEngine.Progress = { [weak self] stage, progress in
            Task { @MainActor in
                guard self?.stageToken == token else { return }
                self?.mergeStage = stage
                self?.mergeFraction = progress
            }
        }
        let child = Task.detached(priority: .userInitiated) {
            try await AudioTimeline.merge(parts, settings: configuration, progress: callback)
        }
        encoder = child
        work = Task {
            defer {
                stageToken = nil
                mergeStage = nil
                mergeFraction = nil
                running = false
                work = nil
                encoder = nil
                endBackgroundTask()
                if path.isEmpty { leaveWork() }
            }
            do {
                let result = try await child.value
                record(result)
                if path.last == .merge { path[path.count - 1] = .result(result) }
            } catch is CancellationError {
                message = cancellationReason
            } catch {
                message = MediaProblem.reported(error, fallback: .encode)
            }
        }
    }

    private func record(_ result: AudioResult) {
        history.insert(result, at: 0)
        if let unlocked = usage.recordExport(key: result.countKey) { newestMilestone = unlocked }
        saveUsage()
    }

    private func update(_ id: UUID, _ state: ExportJob.State) {
        if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].state = state }
    }

    func cancel() {
        cancelQueue = true
        if importing { work?.cancel() }
        else { encoder?.cancel() }
    }

    func skip() { encoder?.cancel() }

    func holdInBackground() {
        guard running, backgroundID == .invalid else { return }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Audio export") { [weak self] in
            Task { @MainActor in
                self?.cancellationReason = L.t("error.interrupted")
                self?.cancel()
                self?.endBackgroundTask()
            }
        }
        if backgroundID == .invalid {
            cancellationReason = L.t("error.interrupted")
            cancel()
        }
    }

    private func endBackgroundTask() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    func backHome() {
        path = []
        message = nil
        leaveWork()
    }

    func leaveWork() {
        if running { cancel(); return }
        if importing { cancel(); return }
        for job in jobs { if let video = job.video { try? MediaFiles.fm.removeItem(at: video.folder) } }
        jobs = []
        trackID = nil
        tags = nil
    }

    func sessionSource(for result: AudioResult) -> (SourceVideo, AudioTrackInfo)? {
        guard let job = jobs.first(where: { $0.result?.id == result.id }), let source = job.video,
              let track = job.info?.tracks.first(where: { $0.id == result.trackID }) else { return nil }
        return (source, track)
    }

    func hide(_ result: AudioResult) {
        do {
            try Data().write(to: MediaFiles.retentionMarker(for: result), options: .atomic)
            history.removeAll { $0.id == result.id }
            retained.insert(result, at: 0)
        } catch {
            message = MediaProblem.reported(error, fallback: .unavailable)
        }
    }

    func remove(_ result: AudioResult) {
        do {
            try MediaFiles.fm.removeItem(at: result.url.deletingLastPathComponent())
            history.removeAll { $0.id == result.id }
            retained.removeAll { $0.id == result.id }
            if path.last == .result(result) { path.removeLast() }
        } catch {
            message = MediaProblem.reported(error, fallback: .missingSource)
        }
    }
}
