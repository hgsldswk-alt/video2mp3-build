import AVFoundation
import AVKit
import SwiftUI

struct LinkImportView: View {
    @ObservedObject var model: AppModel
    @State private var address = ""

    var body: some View {
        Page {
            Notice(text: L.t("link.note"))
            TextField(L.t("link.address"), text: $address, prompt: Text(verbatim: "https://"))
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(start)
                .accessibilityLabel(L.t("link.address"))
                .accessibilityIdentifier("link.address")
                .padding(14)
                .surface()
                .disabled(model.importing)
            if model.importing {
                StageView(stage: .importing, fraction: nil)
                ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "link.cancel", action: model.cancel)
            } else {
                ActionButton(title: L.t("link.download"), icon: "arrow.down", id: "link.download", prominent: true, action: start)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let message = model.message { Notice(text: message, error: true).accessibilityIdentifier("link.error") }
        }
    }

    private func start() { model.importLink(address) }
}

struct SourceVideoActions: View {
    @ObservedObject var model: AppModel
    let source: SourceVideo

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { play; convert }
            VStack { play; convert }
        }
        .disabled(model.running || model.importing)
    }

    private var play: some View {
        ActionButton(title: L.t("video.preview"), icon: "play.rectangle", id: "source.videoPreview") {
            model.path.append(.sourceVideo(source))
        }
    }

    private var convert: some View {
        ActionButton(title: L.t("video.convert"), icon: "film", id: "source.videoConvert") {
            model.path.append(.videoConvert(source))
        }
    }
}

struct SourceVideoPlayer: View {
    let file: URL
    @State private var player = AVPlayer()
    @State private var ready = false
    @State private var message: String?

    var body: some View {
        ZStack {
            Theme.warm.ignoresSafeArea()
            if let message { Notice(text: message, error: true).padding(20) }
            else if !ready { ProgressView(L.t("preview.preparing")) }
            else { VideoPlayer(player: player).accessibilityIdentifier("source.player") }
        }
        .task(id: file) {
            do {
                let item = try await VideoTools.previewItem(file)
                try Task.checkCancellation()
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setActive(true)
                player.replaceCurrentItem(with: item)
                ready = true
                player.play()
            } catch is CancellationError {
                return
            } catch {
                message = MediaProblem.reported(error, fallback: .read)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notice in
            guard let item = notice.object as? AVPlayerItem, item === player.currentItem else { return }
            message = MediaProblem.read.localizedDescription
        }
        .onDisappear {
            player.pause()
            player.replaceCurrentItem(with: nil)
            ready = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

struct VideoConvertView: View {
    let source: SourceVideo
    let preview: () -> Void
    let isInNavigationStack: () -> Bool
    @ObservedObject var delivery: DeliveryActions
    @Environment(\.scenePhase) private var phase
    @State private var session: Task<Void, Never>?
    @State private var token: UUID?
    @State private var output: URL?
    @State private var outputBytes: Int64?
    @State private var stage = ExportStage.encoding
    @State private var fraction: Double?
    @State private var message: String?

    var body: some View {
        Page {
            IconRow(title: source.name, icon: "film", color: Theme.mist, arrow: false).surface()
            if session != nil {
                StageView(stage: stage, fraction: fraction)
                ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "video.cancel") { session?.cancel() }
            } else {
                if let output {
                    IconRow(title: output.lastPathComponent, detail: outputBytes.map(L.bytes),
                            icon: "checkmark.circle.fill", arrow: false).surface()
                    ActionButton(title: L.t("delivery.save"), icon: "arrow.down.to.line", id: "video.save", prominent: true) {
                        delivery.save(output)
                    }
                    ActionButton(title: L.t("video.share"), icon: "square.and.arrow.up", id: "video.share") {
                        delivery.shareFile(output)
                    }
                }
                Notice(text: L.t("video.note"))
                HStack {
                    ForEach(VideoContainer.allCases) { kind in
                        ActionButton(title: kind.label, icon: "film", id: "video.export.\(kind.rawValue)") { convert(kind) }
                    }
                }
                ActionButton(title: L.t("video.preview"), icon: "play.rectangle", id: "video.preview", action: preview)
            }
            if let note = message ?? delivery.message { Notice(text: note, error: message != nil) }
        }
        .onDisappear {
            session?.cancel()
            if !isInNavigationStack(), let output {
                try? MediaFiles.fm.removeItem(at: output.deletingLastPathComponent())
            }
        }
        .onChange(of: phase) { _, next in
            if next == .background, let session {
                message = L.t("error.interrupted")
                session.cancel()
            }
        }
    }

    private func convert(_ kind: VideoContainer) {
        guard session == nil else { return }
        message = nil
        delivery.message = nil
        stage = .encoding
        fraction = nil
        let run = UUID()
        let input = source
        token = run
        let progress: AudioEngine.Progress = { next, progress in
            Task { @MainActor in
                guard token == run else { return }
                stage = next
                fraction = progress
            }
        }
        session = Task {
            defer { session = nil; token = nil }
            let child = Task.detached(priority: .userInitiated) {
                try await VideoTools.convert(input, to: kind, progress: progress)
            }
            do {
                let file = try await withTaskCancellationHandler { try await child.value } onCancel: { child.cancel() }
                if Task.isCancelled {
                    try? MediaFiles.fm.removeItem(at: file.deletingLastPathComponent())
                    return
                }
                if let output { try? MediaFiles.fm.removeItem(at: output.deletingLastPathComponent()) }
                output = file
                outputBytes = try? MediaFiles.fileSize(file)
            } catch is CancellationError {
                return
            } catch {
                message = MediaProblem.reported(error, fallback: .encode)
            }
        }
    }
}

struct MergeView: View {
    @ObservedObject var model: AppModel
    @State private var order: [UUID] = []

    var body: some View {
        Page {
            Notice(text: L.t("merge.note"))
            ForEach(Array(order.enumerated()), id: \.element) { index, id in
                if let job = model.mergeable.first(where: { $0.id == id }) {
                    HStack(spacing: 0) {
                        IconRow(title: job.name, detail: job.audioTrack.map { L.time($0.length) },
                                icon: "waveform", color: Theme.mist, arrow: false)
                        moveButton("arrow.up", key: "merge.up", from: index, to: index - 1)
                        moveButton("arrow.down", key: "merge.down", from: index, to: index + 1)
                    }
                    .padding(.trailing, 6)
                    .surface()
                }
            }
            if let stage = model.mergeStage {
                StageView(stage: stage, fraction: model.mergeFraction)
                ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "merge.cancel", action: model.cancel)
            } else {
                if model.settings.maximumBytes == 0 { Notice(text: L.t("error.range"), error: true) }
                ActionButton(title: L.format("editor.export", model.settings.kind.label), icon: "arrow.triangle.merge",
                             id: "merge.export", prominent: true) { model.merge(order) }
                    .disabled(order.count < 2 || model.settings.maximumBytes == 0)
            }
            if let message = model.message { Notice(text: message, error: true) }
        }
        .onAppear { if order.isEmpty { order = model.mergeable.map(\.id) } }
    }

    private func moveButton(_ icon: String, key: String, from: Int, to: Int) -> some View {
        Button {
            order.swapAt(from, to)
        } label: {
            Image(systemName: icon)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(L.t(key))
        .accessibilityIdentifier("\(key).\(from)")
        .disabled(model.running || !order.indices.contains(to))
    }
}
