import SwiftUI

struct HomeView: View {
    @ObservedObject var model: AppModel
    let photos: () -> Void
    let files: () -> Void
    let choose: (Quality) -> Void

    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    IconMark(icon: "waveform", size: 44)
                    Spacer()
                    Button { model.path.append(.settings) } label: {
                        Image(systemName: "gearshape")
                            .frame(width: 44, height: 44)
                            .foregroundStyle(Theme.forest)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.t("settings.title"))
                    .accessibilityIdentifier("home.settings")
                    .disabled(model.importing || model.running)
                }
                Text(L.t("app.name")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 8) {
                hero
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { fileButton; linkButton }
                    VStack(spacing: 8) { fileButton; linkButton }
                }
            }
            .disabled(model.importing || model.running)
            if model.showSeedBatch {
                ActionButton(title: L.t("seed.batch"), icon: "square.stack", id: "home.seedBatch") { model.importSeed(count: 2) }
                    .disabled(model.importing || model.running)
            }
            if model.importing {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(model.importProgress).tint(Theme.forest).accessibilityIdentifier("home.importing")
                    ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "home.cancelImport", action: model.cancel)
                }
                .padding(12)
                .surface()
            }
            if let message = model.message {
                Notice(text: message, error: true).accessibilityIdentifier("home.error")
            }
            if !model.incoming.isEmpty {
                ActionButton(title: L.format("home.inbox", model.incoming.count), icon: "tray.and.arrow.down",
                             id: "home.inbox") {
                    if model.incoming.count == 1 { model.importFiles(model.incoming) }
                    else { model.path.append(.inbox) }
                }
                    .disabled(model.importing || model.running)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text(L.t("quality.title")).font(.headline).accessibilityAddTraits(.isHeader)
                QualityGrid(selected: model.quality, select: choose).disabled(model.importing || model.running)
            }
            recent
            Text(L.t("home.privacy"))
                .font(.caption)
                .foregroundStyle(Theme.mist)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private var fileButton: some View {
        ActionButton(title: L.t("home.files"), icon: "folder", id: "home.files", action: files)
    }

    private var linkButton: some View {
        ActionButton(title: L.t("link.title"), icon: "link", id: "home.link") {
            model.message = nil
            model.path.append(.link)
        }
    }

    private var hero: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t("home.extract")).font(.title2.bold()).foregroundStyle(Theme.forest)
                    Text(L.t("home.formats")).font(.subheadline).foregroundStyle(Theme.mist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image("HeroArt").resizable().scaledToFit().frame(width: 126, height: 126).accessibilityHidden(true)
            }
            ActionButton(title: L.t("home.choose"), icon: "play.rectangle", id: "home.choose", prominent: true, action: photos)
        }
        .padding(16)
        .background(Theme.hero, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line).allowsHitTesting(false))
        .shadow(color: Theme.ink.opacity(0.07), radius: 12, x: 0, y: 4)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(L.t("history.recent")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if !model.history.isEmpty || !model.retained.isEmpty {
                    Button { model.path.append(.history) } label: {
                        Label(L.t("history.all"), systemImage: "folder")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.forest)
                            .padding(.horizontal, 9)
                            .frame(minHeight: 44)
                            .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.history")
                    .disabled(model.importing || model.running)
                }
            }
            if model.history.isEmpty {
                VStack(spacing: 8) {
                    HStack(spacing: 12) {
                        Image("EmptyArt").resizable().scaledToFit().frame(width: 86, height: 78).accessibilityHidden(true)
                        Text(L.t("history.empty")).font(.subheadline).foregroundStyle(Theme.mist)
                        Spacer(minLength: 0)
                    }
                    ActionButton(title: L.t("home.choose"), icon: "play.rectangle", id: "home.emptyChoose", action: photos)
                        .disabled(model.importing || model.running)
                }
                .padding(14)
                .surface()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.history.prefix(2).enumerated()), id: \.element.id) { index, result in
                        if index > 0 { Divider() }
                        Button { model.path.append(.result(result)) } label: { ResultRow(result: result) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("home.recent.\(index)")
                            .disabled(model.importing || model.running)
                    }
                }
                .surface()
            }
        }
    }
}

struct ResultRow: View {
    let result: AudioResult

    var body: some View {
        IconRow(title: result.sourceName, detail: "\(L.time(result.duration)) · \(L.bytes(result.bytes))",
                icon: result.kind == .mp3 ? "music.note" : "waveform",
                color: result.kind == .mp3 ? Theme.forest : Theme.mist, badge: result.kind.label)
    }
}
