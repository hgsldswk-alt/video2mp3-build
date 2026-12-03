import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SystemDelivery: Identifiable {
    enum Operation {
        case save(URL), share([Any]), folder([AudioResult])
    }
    let id = UUID()
    let operation: Operation
    var temporary: URL? = nil
}

@MainActor
final class DeliveryActions: ObservableObject {
    @Published var item: SystemDelivery?
    @Published var message: String?
    @Published var saving = false
    private var active: SystemDelivery?

    func save(_ url: URL, removeAfter: URL? = nil) {
        guard MediaFiles.fm.fileExists(atPath: url.path) else { message = MediaProblem.missingSource.localizedDescription; return }
        present(SystemDelivery(operation: .save(url), temporary: removeAfter))
    }

    func shareFile(_ url: URL) {
        guard MediaFiles.fm.fileExists(atPath: url.path) else { message = MediaProblem.missingSource.localizedDescription; return }
        present(SystemDelivery(operation: .share([url])))
    }

    func chooseFolder(_ items: [AudioResult]) {
        guard !items.isEmpty else { return }
        present(SystemDelivery(operation: .folder(items)))
    }

    func shareCard(milestone: Int? = nil) {
        let folder = MediaFiles.scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = folder.appendingPathComponent("Video-to-MP3.png")
        do {
            let renderer = ImageRenderer(content: ShareArtwork(milestone: milestone))
            renderer.proposedSize = ProposedViewSize(width: 360, height: 480)
            renderer.scale = 3
            guard let png = renderer.uiImage?.pngData() else { throw MediaProblem.encode }
            try MediaFiles.fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            present(SystemDelivery(operation: .share([url, L.t("card.hashtags")]), temporary: folder))
        } catch {
            try? MediaFiles.fm.removeItem(at: folder)
            message = MediaProblem.reported(error, fallback: .encode)
        }
    }

    private func present(_ next: SystemDelivery) {
        guard item == nil, !saving else {
            if let temporary = next.temporary { try? MediaFiles.fm.removeItem(at: temporary) }
            return
        }
        message = nil
        active = next
        item = next
    }

    func picked(_ urls: [URL], for operation: SystemDelivery.Operation) {
        item = nil
        guard let first = urls.first else { return }
        switch operation {
        case .save:
            message = L.t("delivery.saved")
        case .folder(let items):
            saving = true
            message = L.t("delivery.saving")
            Task {
                defer { saving = false }
                do {
                    try await Task.detached(priority: .userInitiated) { try MediaFiles.saveBatch(items, to: first) }.value
                    message = L.format("delivery.savedAll", items.count)
                } catch let partial as MediaFiles.BatchWriteFailure {
                    let reason = MediaProblem.reported(partial.underlying, fallback: .unavailable)
                    message = L.format("delivery.partial", partial.saved, partial.total, reason)
                } catch {
                    message = MediaProblem.reported(error, fallback: .unavailable)
                }
            }
        case .share:
            break
        }
    }

    func activityCompleted(_ success: Bool, error: Error?) {
        if let error { message = MediaProblem.reported(error, fallback: .unavailable) }
        else if success { message = L.t("delivery.shared") }
        item = nil
    }

    func dismissed() {
        if let temporary = active?.temporary { try? MediaFiles.fm.removeItem(at: temporary) }
        active = nil
    }
}

struct SystemDeliverySheet: UIViewControllerRepresentable {
    let item: SystemDelivery
    let delivery: DeliveryActions

    func makeCoordinator() -> Coordinator { Coordinator(item: item, delivery: delivery) }

    func makeUIViewController(context: Context) -> UIViewController {
        switch item.operation {
        case .share(let items):
            let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
            activity.completionWithItemsHandler = { _, success, _, error in
                Task { @MainActor in delivery.activityCompleted(success, error: error) }
            }
            return activity
        case .save(let url):
            return configure(UIDocumentPickerViewController(forExporting: [url], asCopy: true), context: context)
        case .folder:
            return configure(UIDocumentPickerViewController(forOpeningContentTypes: [.folder]), context: context)
        }
    }

    private func configure(_ picker: UIDocumentPickerViewController, context: Context) -> UIViewController {
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let item: SystemDelivery
        let delivery: DeliveryActions

        init(item: SystemDelivery, delivery: DeliveryActions) {
            self.item = item
            self.delivery = delivery
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            delivery.picked(urls, for: item.operation)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { delivery.item = nil }
    }
}

enum StoreAddress {
    static var url: URL? {
        guard let appID = Bundle.main.object(forInfoDictionaryKey: "AppStoreID") as? String else { return nil }
        return url(appID: appID)
    }

    static func url(appID: String) -> URL? {
        guard (8...16).contains(appID.count), appID.utf8.allSatisfy({ (48...57).contains($0) }),
              appID.first != "0" else { return nil }
        return URL(string: "https://apps.apple.com/app/id\(appID)")
    }
}

struct ShareArtwork: View {
    var milestone: Int?
    var storeURL = StoreAddress.url

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                IconMark(icon: "waveform", size: 40)
                Text(L.t("app.name")).font(.subheadline.weight(.semibold))
                Spacer()
            }
            Spacer(minLength: 0)
            Image("HeroArt").resizable().scaledToFit().frame(width: 151, height: 151)
            Text(milestone.map { L.format("milestone.total", $0) } ?? L.t("card.title"))
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.67)
            Text(L.t("card.hashtags")).font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.mist)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
            if let storeURL, let image = Self.qrImage(for: storeURL) {
                Image(uiImage: image).interpolation(.none).resizable()
                    .frame(width: 84, height: 84).padding(8).background(.white)
                    .accessibilityLabel(L.t("card.qr"))
            } else {
                Text(L.t("card.noLink")).font(.system(size: 12))
                    .foregroundStyle(Theme.mist)
                    .frame(height: 62)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(22)
        .frame(width: 342, height: 462)
        .background(.white, in: RoundedRectangle(cornerRadius: 21))
        .padding(9)
        .frame(width: 360, height: 480)
        .background(LinearGradient(colors: [Theme.forest, Theme.mist], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 24))
        .environment(\.dynamicTypeSize, .medium)
    }

    static func qrImage(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let value = filter.outputImage else { return nil }
        let matrix = value.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext().createCGImage(matrix, from: matrix.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
