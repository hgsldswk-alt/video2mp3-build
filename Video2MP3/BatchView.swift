import SwiftUI

struct BatchView: View {
    @ObservedObject var model: AppModel
    let replace: (UUID) -> Void
    @ObservedObject var delivery: DeliveryActions

    var body: some View {
        Page {
            VStack(alignment: .leading, spacing: 10) {
                Text(L.format("batch.finished", model.results.count, model.jobs.count))
                    .font(.system(.title, design: .rounded).bold().monospacedDigit())
                    .accessibilityIdentifier("batch.count")
                ProgressView(value: Double(model.results.count), total: Double(max(1, model.jobs.count))).tint(Theme.forest)
                if model.importing {
                    ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "batch.cancelImport", action: model.cancel)
                }
                if model.running {
                    HStack {
                        ActionButton(title: L.t("batch.skip"), icon: "forward.end", id: "batch.skip", action: model.skip)
                            .disabled(model.currentJob == nil)
                        ActionButton(title: L.t("batch.cancel"), icon: "stop", id: "batch.cancel", action: model.cancel)
                    }
                }
            }
            .padding(14)
            .surface()
            if model.mergeable.count >= 2 {
                ActionButton(title: L.t("merge.title"), icon: "arrow.triangle.merge", id: "batch.merge") {
                    model.message = nil
                    model.path.append(.merge)
                }
                .disabled(model.running || model.importing || delivery.saving)
            }
            ForEach(Array(model.jobs.enumerated()), id: \.element.id) { index, row in
                rowView(row, index: index)
            }
            if model.hasPending && !model.running && !model.importing {
                QualityGrid(selected: model.quality, select: model.select)
                if model.quality == .custom {
                    CustomOptions(settings: $model.settings)
                    Text(L.t("batch.wholeTrack")).font(.caption).foregroundStyle(Theme.mist)
                }
            }
            if !model.results.isEmpty {
                ActionButton(title: L.t("batch.saveAll"), icon: "folder", id: "batch.saveAll") { delivery.chooseFolder(model.results) }
                    .disabled(model.running || model.importing || delivery.saving)
            }
            if let note = delivery.message { Notice(text: note).accessibilityIdentifier("batch.deliveryMessage") }
            if let message = model.message { Notice(text: message).accessibilityIdentifier("batch.message") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.hasPending && !model.running && !model.importing && !delivery.saving {
                ActionButton(title: L.format("batch.export", model.jobs.filter(\.canExportAudio).count),
                             icon: "arrow.down.to.line", id: "batch.export", prominent: true) { model.export() }
                    .disabled(model.settings.maximumBytes == 0)
                    .padding(.horizontal, 20).padding(.vertical, 8).background(Theme.warm)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ExportJob, index: Int) -> some View {
        switch row.state {
        case .done(let result):
            Button { model.path.append(.result(result)) } label: { ResultRow(result: result) }
                .buttonStyle(.plain).surface().disabled(model.running)
                .accessibilityIdentifier("batch.result.\(index)")
        case .working(let stage, let fraction):
            VStack(alignment: .leading, spacing: 2) {
                IconRow(title: row.name, icon: "waveform", arrow: false)
                StageView(stage: stage, fraction: fraction).padding([.horizontal, .bottom], 12)
            }.surface()
        case .ready:
            VStack(spacing: 0) {
                let hasVideo = row.info?.hasVideo == true
                IconRow(title: row.name,
                        detail: row.audioTrack == nil ? L.t("video.silent") : L.t("batch.ready"),
                        icon: hasVideo ? "film" : "waveform", color: Theme.mist, arrow: false)
                if hasVideo, let source = row.video {
                    SourceVideoActions(model: model, source: source)
                        .padding([.horizontal, .bottom], 12)
                }
            }
            .surface()
        case .failed(let message):
            failed(row, index: index, message: message)
        case .skipped:
            failed(row, index: index, message: L.t("batch.skipped"))
        }
    }

    private func failed(_ row: ExportJob, index: Int, message: String) -> some View {
        VStack(spacing: 0) {
            IconRow(title: row.name, detail: message, icon: "exclamationmark.circle", color: Theme.ochre, arrow: false)
            if !model.running && !model.importing {
                HStack {
                    if row.video != nil {
                        ActionButton(title: L.t("batch.retry"), icon: "arrow.clockwise", id: "batch.retry.\(index)") {
                            model.export(only: row.id)
                        }
                        .disabled(model.settings.maximumBytes == 0)
                    }
                    ActionButton(title: L.t("batch.replace"), icon: "folder", id: "batch.replace.\(index)") { replace(row.id) }
                }
                .padding([.horizontal, .bottom], 12)
            }
        }
        .surface()
    }
}
