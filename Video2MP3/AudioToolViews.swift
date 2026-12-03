import PhotosUI
import SwiftUI
import UIKit

struct AudioEffectsView: View {
    @Binding var settings: ExportSettings
    let stereo: Bool

    private var effects: Binding<AudioEffects> {
        Binding(get: { settings.processing }, set: { settings.effects = $0 == AudioEffects() ? nil : $0 })
    }

    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 12) {
                Picker(selection: effects.speed) {
                    ForEach(AudioEffects.speeds, id: \.self) { rate in
                        Text(L.format("effects.multiplier", rate)).tag(rate)
                    }
                } label: {
                    Label(L.t("effects.speed"), systemImage: "speedometer")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("effects.speed")
                Text(L.t("effects.speedNote")).font(.footnote).foregroundStyle(Theme.mist)
                Divider()
                Toggle(isOn: effects.denoise) {
                    Label(L.t("effects.denoise"), systemImage: "waveform")
                }
                .accessibilityIdentifier("effects.denoise")
                Toggle(isOn: effects.removeVocals) {
                    Label(L.t("effects.vocals"), systemImage: "person.wave.2")
                }
                .disabled(!stereo)
                .accessibilityIdentifier("effects.vocals")
                Text(L.t(stereo ? "effects.vocalsNote" : "effects.vocalsMono"))
                    .font(.footnote).foregroundStyle(Theme.mist)
            }
            .padding(14)
            .surface()

            VStack(alignment: .leading, spacing: 12) {
                Label(L.t("effects.eq"), systemImage: "slider.horizontal.3").font(.headline)
                band("effects.bass", value: effects.bass)
                band("effects.mids", value: effects.mids)
                band("effects.treble", value: effects.treble)
                ActionButton(title: L.t("effects.boost"), icon: "speaker.plus", id: "effects.boost") {
                    effects.bass.wrappedValue = 6
                }
            }
            .padding(14)
            .surface()
            if settings.effects != nil {
                ActionButton(title: L.t("effects.reset"), icon: "arrow.counterclockwise", id: "effects.reset") {
                    settings.effects = nil
                }
            }
        }
    }

    private func band(_ key: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L.t(key))
                Spacer()
                Text(L.format("effects.decibels", Int(value.wrappedValue))).monospacedDigit().foregroundStyle(Theme.mist)
            }
            Slider(value: value, in: -12...12, step: 1)
                .accessibilityLabel(L.t(key))
                .accessibilityValue(L.format("effects.decibels", Int(value.wrappedValue)))
                .accessibilityIdentifier(key)
        }
    }
}

struct TagEditorView: View {
    @ObservedObject var model: AppModel
    let source: SourceVideo
    @State private var artworkPick: PhotosPickerItem?
    @State private var issue: String?

    var body: some View {
        Page {
            Notice(text: L.t("tags.note"))
            if model.tags != nil {
                VStack(alignment: .leading, spacing: 12) {
                    textField("tags.trackTitle", value: field(\.title))
                    textField("tags.artist", value: field(\.artist))
                    textField("tags.album", value: field(\.album))
                }
                .padding(14)
                .surface()
                cover
                if !AudioTags.supports(model.settings.kind) {
                    HStack {
                        formatButton(.mp3)
                        formatButton(.m4a)
                        formatButton(.alac)
                    }
                }
            } else {
                ProgressView(L.t("stage.reading"))
            }
            if let issue { Notice(text: issue, error: true) }
        }
        .task(id: source.id) {
            guard model.tags == nil else { return }
            let incoming = await AudioTags.read(source.file)
            guard !Task.isCancelled, model.editor?.video?.id == source.id else { return }
            model.tags = incoming
        }
        .task(id: artworkPick) {
            guard let artworkPick else { return }
            issue = nil
            do {
                guard let data = try await artworkPick.loadTransferable(type: Data.self) else { throw MediaProblem.artwork }
                let cover = try await Task.detached(priority: .userInitiated) { try AudioTags.cover(from: data) }.value
                try Task.checkCancellation()
                model.tags?.artwork = cover
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { issue = MediaProblem.artwork.localizedDescription }
            }
        }
    }

    private func field(_ key: WritableKeyPath<AudioTags, String>) -> Binding<String> {
        Binding(get: { model.tags?[keyPath: key] ?? "" }, set: { value in
            model.tags?[keyPath: key] = String(value.prefix(250))
        })
    }

    private func textField(_ key: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L.t(key)).font(.subheadline.weight(.semibold))
            TextField(L.t(key), text: value)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(key)
        }
    }

    private var cover: some View {
        VStack(spacing: 10) {
            if let data = model.tags?.artwork, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(L.t("tags.cover"))
            }
            PhotosPicker(selection: $artworkPick, matching: .images) {
                Label(L.t("tags.cover"), systemImage: "photo")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Theme.soft, in: RoundedRectangle(cornerRadius: 14))
            }
            .accessibilityIdentifier("tags.cover")
            if model.tags?.artwork != nil || artworkPick != nil {
                ActionButton(title: L.t("tags.removeCover"), icon: "xmark", id: "tags.removeCover") {
                    artworkPick = nil
                    model.tags?.artwork = nil
                    issue = nil
                }
            }
        }
        .padding(14)
        .surface()
    }

    private func formatButton(_ kind: AudioKind) -> some View {
        ActionButton(title: kind.label, icon: "music.note", id: "tags.format.\(kind.rawValue)") {
            model.select(.custom)
            model.settings.kind = kind
        }
    }
}
