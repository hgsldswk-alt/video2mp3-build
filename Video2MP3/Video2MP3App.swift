import PhotosUI
import StoreKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct Video2MP3App: App {
    var body: some Scene { WindowGroup { RootView().preferredColorScheme(.light) } }
}

struct RootView: View {
    @StateObject private var model = AppModel()
    @StateObject private var delivery = DeliveryActions()
    @State private var photosVisible = false
    @State private var filesVisible = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var replacement: UUID?
    @Environment(\.scenePhase) private var phase
    @Environment(\.requestReview) private var requestReview

    var body: some View {
        NavigationStack(path: $model.path) {
            HomeView(model: model, photos: choosePhotos, files: { chooseFiles() }, choose: pickQuality)
                .navigationDestination(for: Route.self) { route in
                    screen(route)
                        .navigationTitle(title(route))
                        .navigationBarTitleDisplayMode(.inline)
                        .navigationBarBackButtonHidden(true)
                        .toolbar(.visible, for: .navigationBar)
                        .toolbarBackground(Theme.warm, for: .navigationBar)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    if !model.path.isEmpty { model.path.removeLast() }
                                } label: {
                                    Image(systemName: "chevron.left").font(.body.weight(.semibold))
                                        .frame(width: 44, height: 44, alignment: .leading)
                                }
                                .accessibilityLabel(L.t("action.back"))
                                .accessibilityIdentifier("nav.back")
                                .disabled(model.running || model.importing || delivery.saving)
                            }
                        }
                }
        }
        .tint(Theme.forest)
        .photosPicker(isPresented: $photosVisible, selection: $photos, maxSelectionCount: MediaFiles.batchLimit,
                      selectionBehavior: .ordered, matching: .videos, preferredItemEncoding: .current)
        .onChange(of: photos) { _, picks in
            guard !picks.isEmpty else { return }
            photos = []
            model.importPhotos(picks)
        }
        .fileImporter(isPresented: $filesVisible, allowedContentTypes: [.movie, .audio], allowsMultipleSelection: replacement == nil) {
            handleFiles($0)
        }
        .sheet(item: $delivery.item, onDismiss: delivery.dismissed) { item in
            SystemDeliverySheet(item: item, delivery: delivery)
        }
        .onOpenURL { url in
            if url.isFileURL { model.importFiles([url]) }
        }
        .onChange(of: model.path) { _, next in
            if next.isEmpty { model.leaveWork(); model.refreshInbox() }
            delivery.message = nil
        }
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .active { model.seenDay() }
            if phase == .background { model.holdInBackground() }
        }
        .task(id: readyForReview) {
            guard readyForReview else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            guard readyForReview else { return }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
            model.requestReview(version: version) { requestReview() }
        }
    }

    private var readyForReview: Bool {
        phase == .active && model.path.isEmpty && !photosVisible && !filesVisible && delivery.item == nil
            && !delivery.saving && !model.importing && !model.running && model.message == nil
    }

    private func choosePhotos() {
        if model.seed { model.importSeed(count: model.seedCount) }
        else { photosVisible = true }
    }

    private func chooseFiles(replacing id: UUID? = nil) {
        replacement = id
        filesVisible = true
    }

    private func pickQuality(_ choice: Quality) {
        model.select(choice)
        if choice == .custom { model.path.append(.defaults) }
    }

    private func handleFiles(_ result: Result<[URL], Error>) {
        let replace = replacement
        replacement = nil
        switch result {
        case .success(let urls):
            if let replace, let first = urls.first { model.replaceJob(replace, with: first) }
            else { model.importFiles(urls) }
        case .failure(let error):
            if (error as NSError).code != CocoaError.userCancelled.rawValue {
                model.message = MediaProblem.reported(error, fallback: .unavailable)
            }
        }
    }

    @ViewBuilder private func screen(_ route: Route) -> some View {
        switch route {
        case .editor:
            if let job = model.editor, let source = job.video, let info = job.info, let track = model.sourceTrack {
                EditorView(model: model, job: job, source: source, info: info, track: track)
            }
        case .batch: BatchView(model: model, replace: { chooseFiles(replacing: $0) }, delivery: delivery)
        case .result(let result): ResultView(model: model, result: result, delivery: delivery)
        case .history: HistoryView(model: model)
        case .retained: HistoryView(model: model, retained: true)
        case .settings: SettingsView(model: model, delivery: delivery)
        case .defaults:
            Page {
                CustomOptions(settings: $model.settings)
                ActionButton(title: L.t("action.done"), icon: "checkmark", id: "defaults.done", prominent: true) {
                    if !model.path.isEmpty { model.path.removeLast() }
                }
                .disabled(model.settings.maximumBytes == 0)
            }
        case .inbox: InboxView(model: model)
        case .code: CodeView(model: model)
        case .delivery(let result): DeliveryView(model: model, result: result, delivery: delivery)
        case .ringtone(let result): RingtoneView(result: result, delivery: delivery)
        case .milestones: MilestoneView(model: model, delivery: delivery)
        case .help: HelpView()
        case .license: LicenseView()
        case .link: LinkImportView(model: model)
        case .effects:
            AudioEffectsView(settings: $model.settings, stereo: (model.sourceTrack?.channels ?? 0) == 2)
        case .metadata:
            if let source = model.editor?.video { TagEditorView(model: model, source: source) }
        case .merge: MergeView(model: model)
        case .sourceVideo(let source): SourceVideoPlayer(file: source.file)
        case .videoConvert(let source):
            VideoConvertView(source: source, preview: { model.path.append(.sourceVideo(source)) },
                             isInNavigationStack: { model.path.contains(.videoConvert(source)) }, delivery: delivery)
        }
    }

    private func title(_ route: Route) -> String {
        switch route {
        case .editor: return L.t("editor.title")
        case .batch: return L.t("batch.title")
        case .result: return L.t("result.title")
        case .history: return L.t("history.all")
        case .retained: return L.t("history.retained")
        case .inbox: return L.t("inbox.title")
        case .settings: return L.t("settings.title")
        case .defaults: return L.t("quality.custom")
        case .code: return L.t("code.import")
        case .delivery: return L.t("delivery.more")
        case .ringtone: return L.t("ringtone.title")
        case .milestones: return L.t("milestone.title")
        case .help: return L.t("settings.formatHelp")
        case .license: return L.t("settings.credits")
        case .link: return L.t("link.title")
        case .effects: return L.t("effects.title")
        case .metadata: return L.t("tags.title")
        case .merge: return L.t("merge.title")
        case .sourceVideo: return L.t("video.preview")
        case .videoConvert: return L.t("video.convert")
        }
    }
}

struct InboxView: View {
    @ObservedObject var model: AppModel
    @State private var selected: Set<URL> = []

    var body: some View {
        Page {
            Notice(text: L.t("inbox.note"))
            ForEach(Array(model.incoming.enumerated()), id: \.element) { index, url in
                Button {
                    if !selected.insert(url).inserted { selected.remove(url) }
                    else if selected.count > MediaFiles.batchLimit { selected.remove(url) }
                } label: {
                    IconRow(title: url.lastPathComponent, icon: selected.contains(url) ? "checkmark.circle.fill" : "film",
                            arrow: false)
                }
                .buttonStyle(.plain).surface()
                .accessibilityAddTraits(selected.contains(url) ? .isSelected : [])
                .accessibilityIdentifier("inbox.video.\(index)")
            }
            ActionButton(title: L.t("inbox.import"), icon: "tray.and.arrow.down", id: "inbox.import", prominent: true) {
                let files = model.incoming.filter { selected.contains($0) }
                model.backHome()
                model.importFiles(files)
            }
            .disabled(selected.isEmpty)
        }
    }
}
