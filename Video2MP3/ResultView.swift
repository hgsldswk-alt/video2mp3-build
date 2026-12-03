import SwiftUI
import UIKit

struct ResultView: View {
    @ObservedObject var model: AppModel
    let result: AudioResult
    @ObservedObject var delivery: DeliveryActions

    @StateObject private var playback = Playback()
    @State private var compareTask: Task<Void, Never>?
    @State private var message: String?

    var body: some View {
        Page {
            resultCard
            waveformCard
            if let message { Notice(text: message, error: true).accessibilityIdentifier("result.playbackError") }
            if result.silent { Notice(text: L.t("result.silent")) }
            if result.downmixed { Notice(text: L.t("editor.downmix")) }
            if let hint = delivery.message { Notice(text: hint).accessibilityIdentifier("result.deliveryMessage") }
            DeliveryButtons(result: result, delivery: delivery, prefix: "result")
            Button { model.path.append(.delivery(result)) } label: {
                IconRow(title: L.t("delivery.more"), icon: "square.and.arrow.up.on.square")
            }
            .buttonStyle(.plain).surface()
            .accessibilityIdentifier("result.delivery")
            if let number = model.newestMilestone {
                Button {
                    model.newestMilestone = nil
                    model.path.append(.milestones)
                } label: {
                    IconRow(title: L.format("milestone.unlocked", number), icon: "star.circle", color: Theme.ochre)
                }
                .buttonStyle(.plain).surface()
                .accessibilityIdentifier("result.milestone")
            }
            Text(L.t("result.internal")).font(.footnote).foregroundStyle(Theme.mist)
            Button { model.path.append(.ringtone(result)) } label: {
                IconRow(title: L.t("ringtone.title"), icon: "bell", color: Theme.ochre)
            }
            .buttonStyle(.plain).surface()
            .accessibilityIdentifier("result.ringtone")
            ActionButton(title: L.t("action.home"), icon: "house", id: "result.home", action: model.backHome)
        }
        .onDisappear {
            compareTask?.cancel()
            playback.stop()
        }
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                IconMark(icon: "checkmark", color: Theme.forest, size: 44)
                Text(L.t("result.ready")).font(.title2.bold()).accessibilityIdentifier("result.ready")
                Spacer()
                Badge(text: result.kind.label, color: result.kind == .mp3 ? Theme.forest : Theme.mist)
                    .accessibilityIdentifier("result.format")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(result.sourceName).font(.subheadline).foregroundStyle(Theme.mist).lineLimit(2)
                Image(systemName: "arrow.down").font(.caption).foregroundStyle(Theme.mist).accessibilityHidden(true)
                Text(result.name).font(.headline).lineLimit(2).accessibilityIdentifier("result.filename")
            }
            Divider()
            HStack(alignment: .top) {
                metric(L.t("result.sourceSize"), value: L.bytes(result.sourceBytes))
                metric(L.t("result.size"), value: L.bytes(result.bytes))
                metric(L.t("result.duration"), value: L.duration(result.duration), id: "result.duration")
            }
            HStack(alignment: .top) {
                Text(L.format("audio.bitrate", result.bitrate)).font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("result.bitrate")
                Spacer()
                if result.copiedAAC { Badge(text: L.t("result.copied")).accessibilityIdentifier("result.copied") }
                if let limit = result.limit { Badge(text: L.format("result.within", L.bytes(limit))) }
            }
        }
        .padding(14)
        .surface()
    }

    private func metric(_ title: String, value: String, id: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.mist)
            Text(value).font(.system(.body, design: .rounded).weight(.bold)).monospacedDigit()
                .accessibilityIdentifier(id ?? "")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waveformCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(L.t("preview.title")).font(.headline)
            AudioWave(peaks: result.waveform, position: playback.duration > 0 ? playback.position / playback.duration : 0)
            if playback.duration > 0 { PlaybackScrubber(playback: playback, id: "result.seek") }
            HStack(spacing: 8) {
                if let (source, track) = model.sessionSource(for: result) {
                    ActionButton(title: playTitle("preview.source", mode: "original"), icon: playIcon("original"),
                                 id: "result.original") { playOriginal(source, track) }
                }
                ActionButton(title: playTitle("preview.output", mode: "result"), icon: playIcon("result"),
                             id: "result.play") { playOutput() }
            }
        }
        .padding(14)
        .surface()
    }

    private func playTitle(_ key: String, mode: String) -> String {
        playback.mode == mode && playback.playing ? L.t("preview.pause") : L.t(key)
    }

    private func playIcon(_ mode: String) -> String {
        playback.mode == mode && playback.playing ? "pause.fill" : "play.fill"
    }

    private func playOriginal(_ source: SourceVideo, _ track: AudioTrackInfo) {
        if playback.mode == "original" { playback.toggle(); return }
        compareTask?.cancel()
        message = nil
        compareTask = Task {
            do { try await playback.original(source, track: track, range: result.selectedRange, mode: "original") }
            catch is CancellationError { return }
            catch { if !Task.isCancelled { message = MediaProblem.reported(error, fallback: .read) } }
        }
    }

    private func playOutput() {
        compareTask?.cancel()
        if playback.mode == "result" { playback.toggle(); return }
        guard MediaFiles.fm.fileExists(atPath: result.url.path) else {
            message = MediaProblem.missingSource.localizedDescription
            return
        }
        message = nil
        playback.playFile(result.url, seconds: result.duration, mode: "result")
    }
}

struct DeliveryButtons: View {
    let result: AudioResult
    @ObservedObject var delivery: DeliveryActions
    let prefix: String

    var body: some View {
        VStack(spacing: 7) {
            ActionButton(title: L.t("delivery.save"), icon: "folder", id: prefix + ".save", prominent: true) {
                delivery.save(result.url)
            }
            ActionButton(title: L.t("delivery.share"), icon: "square.and.arrow.up", id: prefix + ".share") {
                delivery.shareFile(result.url)
            }
        }
    }
}

struct DeliveryView: View {
    @ObservedObject var model: AppModel
    let result: AudioResult
    @ObservedObject var delivery: DeliveryActions

    var body: some View {
        Page {
            ResultRow(result: result).surface()
            DeliveryButtons(result: result, delivery: delivery, prefix: "delivery")
            VStack(spacing: 0) {
                Button { delivery.shareCard() } label: {
                    IconRow(title: L.t("delivery.card"), detail: L.t("delivery.cardDetail"), icon: "photo.on.rectangle",
                            color: Theme.mist)
                }
                .buttonStyle(.plain).accessibilityIdentifier("delivery.card")
                Divider()
                Button {
                    UIPasteboard.general.string = PresetCode.make(modelSettings)
                    delivery.message = L.t("code.copied")
                } label: {
                    IconRow(title: L.t("code.copy"), detail: L.t("code.copyDetail"), icon: "doc.on.doc")
                }
                .buttonStyle(.plain).accessibilityIdentifier("delivery.code")
                Divider()
                Button { model.path.append(.ringtone(result)) } label: {
                    IconRow(title: L.t("ringtone.title"), icon: "bell", color: Theme.ochre)
                }
                .buttonStyle(.plain).accessibilityIdentifier("delivery.ringtone")
            }
            .surface()
            if let note = delivery.message { Notice(text: note).accessibilityIdentifier("delivery.message") }
        }
    }

    private var modelSettings: ExportSettings {
        if result.copiedAAC { return .original }
        let rate = ExportSettings.rates.min { abs($0 - result.bitrate) < abs($1 - result.bitrate) } ?? 192
        return ExportSettings(kind: result.kind, bitrate: rate)
    }
}

struct RingtoneView: View {
    let result: AudioResult
    @ObservedObject var delivery: DeliveryActions
    @State private var making = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        Page {
            Text(L.t("ringtone.intro")).font(.subheadline).foregroundStyle(Theme.mist)
            VStack(spacing: 0) {
                IconRow(title: L.t("ringtone.stepOne"), icon: "1.circle", arrow: false)
                Divider()
                IconRow(title: L.t("ringtone.stepTwo"), icon: "2.circle", arrow: false)
                Divider()
                IconRow(title: L.t("ringtone.stepThree"), icon: "3.circle", arrow: false)
            }
            .surface()
            if making { ProgressView(L.t("stage.encoding")) }
            ActionButton(title: L.t("ringtone.prepare"), icon: "bell.badge", id: "ringtone.prepare", prominent: true) {
                making = true
                task = Task {
                    defer { making = false; task = nil }
                    do {
                        let url = try await AudioEngine.ringtone(from: result)
                        guard !Task.isCancelled else {
                            try? MediaFiles.fm.removeItem(at: url.deletingLastPathComponent())
                            return
                        }
                        delivery.save(url, removeAfter: url.deletingLastPathComponent())
                    } catch is CancellationError {
                        return
                    } catch {
                        delivery.message = MediaProblem.reported(error, fallback: .encode)
                    }
                }
            }
            .disabled(making)
            if let hint = delivery.message { Notice(text: hint).accessibilityIdentifier("ringtone.status") }
        }
        .onDisappear { task?.cancel() }
    }
}
