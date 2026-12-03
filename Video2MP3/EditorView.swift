import AVFoundation
import SwiftUI
import UIKit

struct EditorView: View {
    @ObservedObject var model: AppModel
    let job: ExportJob
    let source: SourceVideo
    let info: VideoInfo
    let track: AudioTrackInfo

    @StateObject private var playback = Playback()
    @State private var previewTask: Task<Void, Never>?
    @State private var previewURL: URL?
    @State private var previewWorking = false
    @State private var previewError: String?
    @State private var wave: [Float] = []
    @State private var waveWorking = false
    @State private var thumbnail: CGImage?
    @State private var details = false
    @State private var diagnosticCopied = false

    var body: some View {
        Page {
            sourceCard
            QualityGrid(selected: model.quality, select: model.select)
                .disabled(model.running)
            previewCard
            audioTools
            if model.quality == .custom {
                CustomOptions(settings: $model.settings, duration: track.length, waveform: wave)
                    .disabled(model.running)
            }
            if let message = model.message {
                VStack(spacing: 8) {
                    Notice(text: message, error: true).accessibilityIdentifier("editor.error")
                    ActionButton(title: L.t("diagnostics.copy"), icon: "doc.on.doc", id: "editor.copyDiagnostics") {
                        UIPasteboard.general.string = [
                            message,
                            source.file.pathExtension.uppercased(),
                            model.settings.kind.label,
                            "iOS " + UIDevice.current.systemVersion
                        ].joined(separator: "\n")
                        diagnosticCopied = true
                    }
                    if diagnosticCopied {
                        Text(L.t("diagnostics.copied")).font(.footnote).foregroundStyle(Theme.mist)
                    }
                }
            }
            if let previewError { Notice(text: previewError, error: true).accessibilityIdentifier("editor.previewError") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 7) {
                if case .working(let stage, let fraction) = job.state {
                    StageView(stage: stage, fraction: fraction)
                }
                if model.running {
                    ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "editor.cancel", action: model.cancel)
                } else {
                    ActionButton(title: L.format("editor.export", model.settings.kind.label), icon: "arrow.down.to.line",
                                 id: "editor.export", prominent: true) {
                        resetPreview()
                        diagnosticCopied = false
                        model.export()
                    }
                    .disabled(!valid)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Theme.warm)
        }
        .task(id: model.running ? -1 : track.id) { if !model.running { await loadWaveform() } }
        .task(id: source.id) { if info.hasVideo { await loadThumbnail() } }
        .onChange(of: model.settings) { _, _ in resetPreview() }
        .onChange(of: track.id) { _, _ in resetPreview() }
        .onDisappear { resetPreview() }
    }

    private var resolved: AudioRange? {
        try? AudioRange.resolve(start: model.settings.trimStart, end: model.settings.trimEnd, duration: track.length)
    }

    private var valid: Bool { resolved != nil && model.settings.maximumBytes != 0 && compatibleTags }
    private var compatibleTags: Bool { model.tags?.isEmpty != false || AudioTags.supports(model.settings.kind) }

    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 62, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                } else {
                    IconMark(icon: info.hasVideo ? "film" : "waveform", color: Theme.mist, size: 53)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.name).font(.headline).lineLimit(2)
                    Text("\(L.time(info.seconds)) · \(L.bytes(source.bytes))").font(.subheadline).foregroundStyle(Theme.mist)
                    Text(L.format("editor.trackSummary", info.tracks.count, track.channels))
                        .font(.caption).foregroundStyle(Theme.mist)
                }
            }
            if info.hasVideo {
                SourceVideoActions(model: model, source: source)
            }
            if info.tracks.count > 1 {
                Button {
                    details.toggle()
                } label: {
                    Label(L.t("editor.tracks"), systemImage: details ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.forest)
                .accessibilityIdentifier("editor.tracks")
                .disabled(model.running)
                if details {
                    ForEach(Array(info.tracks.enumerated()), id: \.element.id) { index, row in
                        Button {
                            model.trackID = row.id
                            model.settings.trimStart = nil
                            model.settings.trimEnd = nil
                        } label: {
                            IconRow(title: trackName(row, index: index), icon: track.id == row.id ? "checkmark" : "waveform",
                                    arrow: false)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.running)
                        .accessibilityAddTraits(track.id == row.id ? .isSelected : [])
                        .accessibilityIdentifier("editor.track.\(index)")
                    }
                }
            }
            if track.channels > 2 && !(track.isAAC && model.settings.canCopyAAC) {
                Notice(text: L.t("editor.downmix"))
            }
            if model.quality == .original {
                Text(L.t("editor.originalMode")).font(.caption).foregroundStyle(Theme.mist)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .surface()
    }

    private var audioTools: some View {
        VStack(spacing: 0) {
            Button { model.path.append(.effects) } label: {
                IconRow(title: L.t("effects.title"), icon: "slider.horizontal.3", color: Theme.mist)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("editor.effects")
            Divider()
            Button { model.path.append(.metadata) } label: {
                IconRow(title: L.t("tags.title"), icon: "tag", color: Theme.forest)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("editor.metadata")
            if !compatibleTags { Notice(text: L.t("error.metadataFormat"), error: true).padding(12) }
        }
        .surface()
        .disabled(model.running)
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("preview.title")).font(.headline)
            if model.quality != .custom {
                if waveWorking && wave.isEmpty { ProgressView().accessibilityLabel(L.t("stage.analyzing")) }
                else {
                    AudioWave(peaks: wave, position: playback.duration > 0 ? playback.position / playback.duration : nil)
                }
            }
            if playback.duration > 0 {
                PlaybackScrubber(playback: playback, id: "editor.seek")
            }
            HStack {
                ActionButton(title: label("preview.source", active: "original"),
                             icon: icon("original"), id: "editor.originalPreview") { preview(processed: false) }
                ActionButton(title: label("preview.processed", active: "processed"),
                             icon: icon("processed"), id: "editor.processedPreview") { preview(processed: true) }
            }
            .disabled(!valid || previewWorking || model.running)
            if model.quality != .custom {
                ActionButton(title: L.t("custom.trim"), icon: "scissors", id: "editor.trimQuick") {
                    model.select(.custom)
                    model.settings.trimStart = 0
                }
                .disabled(model.running)
            }
            if previewWorking {
                ProgressView(L.t("preview.preparing")).accessibilityIdentifier("editor.previewProgress")
                ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "editor.cancelPreview", action: resetPreview)
            }
        }
        .padding(14)
        .surface()
    }

    private func label(_ key: String, active: String) -> String {
        playback.mode == active && playback.playing ? L.t("preview.pause") : L.t(key)
    }

    private func icon(_ active: String) -> String { playback.mode == active && playback.playing ? "pause.fill" : "play.fill" }

    private func trackName(_ track: AudioTrackInfo, index: Int) -> String {
        guard let label = track.label, label != "und",
              let language = Locale.current.localizedString(forLanguageCode: label) else {
            return L.format("editor.trackNumber", index + 1)
        }
        return L.format("editor.trackLanguage", index + 1, language)
    }

    private func loadWaveform() async {
        wave = []
        waveWorking = true
        defer { if !Task.isCancelled { waveWorking = false } }
        if let result = try? await AudioEngine.waveform(source: source.file, track: track), !Task.isCancelled { wave = result }
    }

    private func loadThumbnail() async {
        let thumbnailer = AVAssetImageGenerator(asset: MediaFiles.localAsset(source.file))
        thumbnailer.maximumSize = CGSize(width: 192, height: 144)
        thumbnailer.appliesPreferredTrackTransform = true
        if let frame = try? await thumbnailer.image(at: .zero), !Task.isCancelled { thumbnail = frame.image }
    }

    private func preview(processed: Bool) {
        let mode = processed ? "processed" : "original"
        if playback.mode == mode { playback.toggle(); return }
        guard let range = resolved else { return }
        previewError = nil
        previewWorking = true
        let configuration = model.settings
        let tags = model.tags
        previewTask = Task {
            defer { if !Task.isCancelled { previewWorking = false; previewTask = nil } }
            do {
                if processed {
                    let url: URL
                    if let previewURL { url = previewURL }
                    else {
                        url = try await AudioEngine.preview(source, track: track, settings: configuration, tags: tags)
                        if Task.isCancelled {
                            try? MediaFiles.fm.removeItem(at: url)
                            return
                        }
                        previewURL = url
                    }
                    playback.playFile(url, seconds: range.duration / configuration.processing.playbackRate, mode: mode)
                } else {
                    try await playback.original(source, track: track, range: range, mode: mode)
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { previewError = MediaProblem.reported(error, fallback: .read) }
            }
        }
    }

    private func resetPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewWorking = false
        playback.stop()
        if let previewURL { try? MediaFiles.fm.removeItem(at: previewURL); self.previewURL = nil }
        previewError = nil
    }
}

struct PlaybackScrubber: View {
    @ObservedObject var playback: Playback
    let id: String

    var body: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(get: { playback.position }, set: { playback.seek($0) }),
                   in: 0...max(0.05, playback.duration))
                .accessibilityLabel(L.t("preview.position"))
                .accessibilityIdentifier(id)
            HStack {
                Text(L.time(playback.position))
                Spacer()
                Text(L.time(playback.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.mist)
        }
    }
}

struct StageView: View {
    let stage: ExportStage
    let fraction: Double?

    var body: some View {
        if let fraction {
            ProgressView(value: max(0, min(1, fraction))) {
                Text(stage.title)
            } currentValueLabel: {
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
            }
            .tint(Theme.forest)
            .accessibilityIdentifier("export.progress")
        } else {
            ProgressView(stage.title).tint(Theme.forest).accessibilityIdentifier("export.progress")
        }
    }
}
