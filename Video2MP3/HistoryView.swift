import SwiftUI

struct HistoryView: View {
    @ObservedObject var model: AppModel
    var retained = false
    @State private var deleting: AudioResult?
    @State private var keepsAudio = false

    var body: some View {
        Page {
            let rows = retained ? model.retained : model.history
            if rows.isEmpty { Notice(text: L.t("history.empty")) }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, result in
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Button { model.path.append(.result(result)) } label: {
                            IconRow(title: result.sourceName,
                                    detail: "\(L.time(result.duration)) · \(L.bytes(result.bytes)) · \(result.date.formatted(date: .abbreviated, time: .shortened))",
                                    icon: "music.note", badge: result.kind.label, arrow: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("history.result.\(index)")
                        Menu {
                            if !retained {
                                Button(L.t("history.hide")) { keepsAudio = true; deleting = result }
                                    .accessibilityIdentifier("history.hide.\(index)")
                            }
                            Button(L.t("history.deleteAudio"), role: .destructive) { keepsAudio = false; deleting = result }
                                .accessibilityIdentifier("history.delete.\(index)")
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(L.t("history.manage"))
                        .accessibilityIdentifier("history.menu.\(index)")
                    }
                    if deleting == result {
                        Divider()
                        Notice(text: L.t(keepsAudio ? "history.hideConfirm" : "history.deleteConfirm"))
                            .padding(10)
                        HStack {
                            ActionButton(title: L.t("action.cancel"), icon: "xmark", id: "history.cancel") { deleting = nil }
                            ActionButton(title: L.t("action.confirm"), icon: "checkmark", id: "history.confirm") {
                                if keepsAudio { model.hide(result) }
                                else { model.remove(result) }
                                deleting = nil
                            }
                        }.padding([.horizontal, .bottom], 10)
                    }
                }
                .surface()
            }
            if !retained && !model.retained.isEmpty {
                ActionButton(title: L.t("history.retained"), icon: "archivebox", id: "history.retained") {
                    model.path.append(.retained)
                }
            }
            if let message = model.message { Notice(text: message, error: true) }
        }
    }
}
