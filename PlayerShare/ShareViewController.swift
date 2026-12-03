import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let cardView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusIconView = UIImageView()
    private let statusLabel = UILabel()
    private var hasStartedImport = false

    override func viewDidLoad() {
        super.viewDidLoad()
        isModalInPresentation = true
        view.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        setupCard()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStartedImport else { return }
        hasStartedImport = true
        Task { @MainActor [weak self] in
            await self?.processSharedItems()
        }
    }

    private func setupCard() {
        cardView.layer.cornerRadius = 24
        cardView.layer.cornerCurve = .continuous
        cardView.clipsToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cardView)

        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusIconView.tintColor = .label
        statusIconView.isHidden = true
        statusIconView.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.text = "Adding to Player…"
        statusLabel.font = UIFontMetrics(forTextStyle: .headline).scaledFont(
            for: .systemFont(ofSize: 16, weight: .semibold)
        )
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .label
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2

        let iconBox = UIView()
        iconBox.translatesAutoresizingMaskIntoConstraints = false
        iconBox.addSubview(spinner)
        iconBox.addSubview(statusIconView)

        let stack = UIStackView(arrangedSubviews: [iconBox, statusLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        cardView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            cardView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
            cardView.heightAnchor.constraint(greaterThanOrEqualToConstant: 56),

            iconBox.widthAnchor.constraint(equalToConstant: 24),
            iconBox.heightAnchor.constraint(equalToConstant: 24),
            spinner.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            statusIconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            statusIconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),

            stack.topAnchor.constraint(equalTo: cardView.contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: cardView.contentView.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: cardView.contentView.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: cardView.contentView.trailingAnchor, constant: -24)
        ])
    }

    private func processSharedItems() async {
        guard let incomingDir = AppGroup.incomingDirectoryURL() else {
            finish(copiedCount: 0)
            return
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: incomingDir, withIntermediateDirectories: true)

        let extensionItems = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = extensionItems.flatMap { $0.attachments ?? [] }

        var copiedCount = 0
        for provider in providers {
            if await ShareFileCopier.copyAttachment(provider, into: incomingDir) {
                copiedCount += 1
            }
        }

        finish(copiedCount: copiedCount)
    }

    private func finish(copiedCount: Int) {
        spinner.stopAnimating()
        spinner.isHidden = true

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        if copiedCount > 0 {
            statusIconView.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: symbolConfig)
            statusLabel.text = copiedCount == 1 ? "Added to Library" : "Added \(copiedCount) Files"
        } else {
            statusIconView.image = UIImage(systemName: "exclamationmark.circle", withConfiguration: symbolConfig)
            statusLabel.text = "Nothing to Add"
        }
        statusIconView.isHidden = false

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}

/// Non-isolated file staging helper so XPC callbacks never assert `@MainActor`.
private enum ShareFileCopier {
    @MainActor
    static func copyAttachment(_ provider: NSItemProvider, into incomingDir: URL) async -> Bool {
        let suggestedName = provider.suggestedName

        if let mediaType = preferredMediaTypeIdentifier(for: provider) {
            return await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: mediaType) { tempURL, _ in
                    guard let tempURL else {
                        continuation.resume(returning: false)
                        return
                    }
                    let filename = buildFilename(tempURL: tempURL, suggestedName: suggestedName)
                    let ok = atomicStageAndMove(from: tempURL, filename: filename, into: incomingDir)
                    continuation.resume(returning: ok)
                }
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let url = item as? URL {
                        resolvedURL = url
                    } else if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        resolvedURL = nil
                    }

                    guard let fileURL = resolvedURL, fileURL.isFileURL else {
                        continuation.resume(returning: false)
                        return
                    }

                    let accessed = fileURL.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            fileURL.stopAccessingSecurityScopedResource()
                        }
                    }

                    let filename = buildFilename(tempURL: fileURL, suggestedName: suggestedName)
                    let ok = atomicStageAndMove(from: fileURL, filename: filename, into: incomingDir)
                    continuation.resume(returning: ok)
                }
            }
        }

        return false
    }

    private static func preferredMediaTypeIdentifier(for provider: NSItemProvider) -> String? {
        for id in provider.registeredTypeIdentifiers {
            if let type = UTType(id), type.conforms(to: .audio) || type.conforms(to: .movie) {
                return id
            }
        }
        return nil
    }

    private static func atomicStageAndMove(from sourceURL: URL, filename: String, into incomingDir: URL) -> Bool {
        let fm = FileManager.default
        // Write to a hidden file first so LibrarySync (.skipsHiddenFiles) never ingests a half-written file.
        let stagingURL = incomingDir.appendingPathComponent(".staging-\(UUID().uuidString)")
        do {
            try fm.copyItem(at: sourceURL, to: stagingURL)
        } catch {
            try? fm.removeItem(at: stagingURL)
            return false
        }

        let base = incomingDir.appendingPathComponent(filename)
        let stem = base.deletingPathExtension().lastPathComponent
        let ext = base.pathExtension

        var attempt = 1
        while attempt <= 1000 {
            let candidateName = attempt == 1
                ? filename
                : (ext.isEmpty ? "\(stem) \(attempt)" : "\(stem) \(attempt).\(ext)")
            let destination = incomingDir.appendingPathComponent(candidateName)
            do {
                try fm.moveItem(at: stagingURL, to: destination)
                return true
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                attempt += 1
                continue
            } catch {
                try? fm.removeItem(at: stagingURL)
                return false
            }
        }

        try? fm.removeItem(at: stagingURL)
        return false
    }

    private static func buildFilename(tempURL: URL, suggestedName: String?) -> String {
        let tempExt = tempURL.pathExtension
        let rawName: String

        if let suggestedName, !suggestedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let suggestedExt = (suggestedName as NSString).pathExtension
            if !suggestedExt.isEmpty && SupportedMediaFormat(fileExtension: suggestedExt) != nil {
                rawName = suggestedName
            } else if !tempExt.isEmpty {
                rawName = "\(suggestedName).\(tempExt)"
            } else {
                rawName = suggestedName
            }
        } else if !tempURL.lastPathComponent.isEmpty {
            rawName = tempURL.lastPathComponent
        } else {
            rawName = tempExt.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(tempExt)"
        }

        let last = (rawName as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = String(last.drop(while: { $0 == "." }))
        return stripped.isEmpty ? UUID().uuidString : stripped
    }
}
