import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController, UIDocumentPickerDelegate {
    private let status = UILabel()
    private let progress = UIActivityIndicatorView(style: .medium)
    private let save = UIButton(type: .system)
    private let close = UIButton(type: .system)
    private var staging: Task<Void, Never>?
    private var urls: [URL] = []
    private let scratch = FileManager.default.temporaryDirectory
        .appendingPathComponent("VideoHandoff-\(UUID().uuidString)", isDirectory: true)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = L.t("stage.importing")
        status.font = .preferredFont(forTextStyle: .body)
        status.adjustsFontForContentSizeCategory = true
        status.textAlignment = .center
        status.numberOfLines = 0
        status.accessibilityIdentifier = "extension.status"
        save.setTitle(L.t("action.save"), for: .normal)
        save.accessibilityIdentifier = "extension.save"
        save.addTarget(self, action: #selector(chooseFolder), for: .touchUpInside)
        save.isHidden = true
        close.setTitle(L.t("action.close"), for: .normal)
        close.accessibilityIdentifier = "extension.close"
        close.addTarget(self, action: #selector(finish), for: .touchUpInside)
        progress.hidesWhenStopped = true
        progress.startAnimating()
        let stack = UIStackView(arrangedSubviews: [progress, status, save, close])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            save.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        staging = Task { [weak self, scratch] in
            do {
                let files = try await Self.stage(providers, into: scratch)
                try Task.checkCancellation()
                self?.urls = files
                self?.status.text = L.t("handoff.instructions")
                self?.save.isHidden = false
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: scratch)
            } catch {
                try? FileManager.default.removeItem(at: scratch)
                self?.status.text = L.t("handoff.failed")
            }
            self?.progress.stopAnimating()
            UIAccessibility.post(notification: .layoutChanged, argument: self?.status)
        }
    }

    @objc private func chooseFolder() {
        guard !urls.isEmpty else { return }
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !urls.isEmpty else { return }
        status.text = L.t("handoff.saved")
        save.isHidden = true
        UIAccessibility.post(notification: .layoutChanged, argument: status)
    }

    @objc private func finish() {
        staging?.cancel()
        try? FileManager.default.removeItem(at: scratch)
        extensionContext?.completeRequest(returningItems: nil)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed {
            staging?.cancel()
            try? FileManager.default.removeItem(at: scratch)
        }
    }

    private nonisolated static func stage(_ providers: [NSItemProvider], into folder: URL) async throws -> [URL] {
        guard (1...20).contains(providers.count) else { throw CocoaError(.fileReadUnknown) }
        var urls: [URL] = []
        for (index, provider) in providers.enumerated() {
            try Task.checkCancellation()
            let slot = folder.appendingPathComponent(String(index), isDirectory: true)
            try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
            urls.append(try await save(provider, into: slot))
        }
        return urls
    }

    private nonisolated static func save(_ provider: NSItemProvider, into slot: URL) async throws -> URL {
        let movie = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.first { $0.conforms(to: .movie) }
        if let movie {
            do {
                return try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, Error>) in
                    _ = provider.loadFileRepresentation(forTypeIdentifier: movie.identifier) { url, error in
                        done.resume(with: Result {
                            guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                            return try copy(url, into: slot, suggested: provider.suggestedName, type: movie)
                        })
                    }
                }
            } catch {
                guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { throw error }
            }
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL, Error>) in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                done.resume(with: Result {
                    let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    guard let url, url.isFileURL, let type = UTType(filenameExtension: url.pathExtension),
                          type.conforms(to: .movie) else { throw error ?? CocoaError(.fileReadUnsupportedScheme) }
                    return try copy(url, into: slot, suggested: provider.suggestedName, type: type)
                })
            }
        }
    }

    private nonisolated static func copy(_ url: URL, into slot: URL, suggested: String?, type: UTType) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var issue: NSError?
        var saved: Result<URL, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &issue) { readable in
            saved = Result {
                guard try readable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let cleaned = suggested.map { ($0 as NSString).lastPathComponent } ?? readable.lastPathComponent
                var target = slot.appendingPathComponent(cleaned.isEmpty || cleaned.hasPrefix(".") ? "Video" : cleaned)
                if UTType(filenameExtension: target.pathExtension)?.conforms(to: .movie) != true {
                    let suffix = readable.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "mov") : readable.pathExtension
                    target = target.appendingPathExtension(suffix)
                }
                try FileManager.default.copyItem(at: readable, to: target)
                return target
            }
        }
        if let saved { return try saved.get() }
        if let issue { throw issue }
        throw CocoaError(.fileReadUnknown)
    }
}
