import StoreKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var delivery: DeliveryActions
    @Environment(\.requestReview) private var requestReview
    @Environment(\.openURL) private var openURL
    @State private var note: String?

    var body: some View {
        Page {
            VStack(spacing: 0) {
                row("code.import", "text.viewfinder", "settings.code") { model.path.append(.code) }
                Divider()
                row("milestone.title", "star.circle", "settings.milestones") { model.path.append(.milestones) }
                Divider()
                row("settings.formatHelp", "info.circle", "settings.help") { model.path.append(.help) }
                Divider()
                row("settings.credits", "book.closed", "settings.license") { model.path.append(.license) }
            }
            .surface()
            VStack(spacing: 0) {
                row("delivery.card", "photo.on.rectangle", "settings.shareCard", action: { delivery.shareCard() })
                Divider()
                row("settings.rate", "star", "settings.rate") {
                    if let url = StoreAddress.url,
                       let review = URL(string: url.absoluteString + "?action=write-review") { openURL(review) }
                    else { requestReview() }
                }
                Divider()
                row("settings.cleanup", "trash", "settings.clear") {
                    if !model.importing && !model.running && !delivery.saving {
                        MediaFiles.clearTemporary()
                        note = L.t("settings.cleaned")
                    }
                }
            }
            .surface()
            if let note { Notice(text: note).accessibilityIdentifier("settings.status") }
            Notice(text: L.t("settings.privacy"))
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            let feedbackAddress: URLComponents? = {
                var components = URLComponents(string: "mailto:2522855586@qq.com")
                components?.queryItems = [URLQueryItem(name: "subject", value: "Video to MP3 \(version) Feedback")]
                return components
            }()
            if let feedbackAddress, let feedbackURL = feedbackAddress.url {
                let email = feedbackAddress.path
                Link(destination: feedbackURL) {
                    IconRow(title: L.t("settings.feedback"), detail: email, icon: "envelope", color: Theme.mist, arrow: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.feedback")
                .surface()
            }
        }
    }

    private func row(_ text: String, _ icon: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { IconRow(title: L.t(text), icon: icon, color: Theme.mist) }
            .buttonStyle(.plain).accessibilityIdentifier(id)
    }
}

struct CodeView: View {
    @ObservedObject var model: AppModel
    @State private var draft = ""
    @State private var preview: ExportSettings?
    @State private var invalid = false
    @FocusState private var editing: Bool

    var body: some View {
        Page {
            Text(L.t("code.explain")).font(.subheadline).foregroundStyle(Theme.mist)
            TextField("V2MP3:MP3:192", text: $draft)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .focused($editing)
                .accessibilityLabel(L.t("code.input"))
                .accessibilityIdentifier("code.input")
                .onChange(of: draft) { _, _ in preview = nil; invalid = false }
            ActionButton(title: L.t("code.preview"), icon: "eye", id: "code.preview", prominent: true) {
                editing = false
                preview = PresetCode.parse(draft)
                invalid = preview == nil
            }
            if invalid {
                Notice(text: L.t("code.invalid"), error: true).accessibilityIdentifier("code.error")
            }
            if let preview {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L.t("code.preview")).font(.headline).accessibilityIdentifier("code.review")
                    IconRow(title: preview.kind.label,
                            detail: preview.preserveAAC ? L.t("quality.originalDetail") : L.format("audio.bitrate", preview.bitrate),
                            icon: "waveform", arrow: false)
                    ActionButton(title: L.t("code.apply"), icon: "checkmark", id: "code.apply", prominent: true) {
                        model.apply(preview)
                        model.backHome()
                    }
                }
                .padding(14)
                .surface()
            }
        }
    }
}

struct MilestoneView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var delivery: DeliveryActions

    var body: some View {
        Page {
            Text(L.format("milestone.total", model.usage.counted.count))
                .font(.system(.largeTitle, design: .rounded).bold())
            VStack(spacing: 0) {
                ForEach(UsageProgress.milestones, id: \.self) { milestone in
                    let unlocked = model.usage.reached.contains(milestone)
                    IconRow(title: L.format("milestone.total", milestone),
                            detail: unlocked ? L.t("milestone.earned") : L.t("milestone.pending"),
                            icon: unlocked ? "star.circle.fill" : "lock",
                            color: unlocked ? Theme.ochre : Theme.mist, arrow: false)
                    if unlocked {
                        ActionButton(title: L.t("milestone.share"), icon: "square.and.arrow.up",
                                     id: "milestone.share.\(milestone)") { delivery.shareCard(milestone: milestone) }
                            .padding([.horizontal, .bottom], 12)
                    }
                    if milestone != UsageProgress.milestones.last { Divider() }
                }
            }.surface()
        }
    }
}

struct HelpView: View {
    var body: some View {
        Page {
            VStack(spacing: 0) {
                IconRow(title: L.t("quality.standard"), detail: L.t("help.mp3"), icon: "music.note", arrow: false)
                Divider()
                IconRow(title: L.t("quality.original"), detail: L.t("editor.originalMode"), icon: "opticaldisc",
                        color: Theme.mist, arrow: false)
                Divider()
                IconRow(title: L.t("custom.limit"), detail: L.t("help.size"), icon: "gauge", color: Theme.ochre, arrow: false)
                Divider()
                IconRow(title: L.t("video.convert"), detail: L.t("video.note"), icon: "film", color: Theme.mist, arrow: false)
                Divider()
                IconRow(title: L.t("link.title"), detail: L.t("link.note"), icon: "link", arrow: false)
            }.surface()
        }
    }
}

struct LicenseView: View {
    private var license: String {
        guard let url = Bundle.main.url(forResource: "COPYING", withExtension: nil) else { return L.t("license.unavailable") }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? L.t("license.unavailable")
    }

    var body: some View {
        Page {
            Text(L.t("license.credit")).font(.subheadline)
            if let website = URL(string: "https://lame.sourceforge.io/") {
                Link(L.t("license.site"), destination: website)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("license.site")
            }
            Text(license).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
        }
    }
}
