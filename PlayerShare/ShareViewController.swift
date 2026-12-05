import Synchronization
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let cardView = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusIconView = UIImageView()
    private let statusLabel = UILabel()
    private var hasStartedImport = false
    private var importTask: Task<Void, Never>?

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
        importTask = Task { @MainActor [weak self] in
            await self?.processSharedItems()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed {
            importTask?.cancel()
            importTask = nil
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

        let copiedCount = await ShareFileCopier.copyAttachments(providers, into: incomingDir, maxConcurrent: 2)
        guard !Task.isCancelled else { return }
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

/// Holds non-Sendable `NSItemProvider` attachments on `@MainActor` so bounded worker tasks can dequeue them safely.
@MainActor
private final class ShareProviderQueue {
    private var providers: [NSItemProvider]
    private var nextIndex = 0

    init(_ providers: [NSItemProvider]) {
        self.providers = providers
    }

    func next() -> NSItemProvider? {
        guard nextIndex < providers.count else { return nil }
        let provider = providers[nextIndex]
        nextIndex += 1
        return provider
    }
}

/// Non-isolated file staging helper so XPC callbacks never assert `@MainActor`.
private enum ShareFileCopier {
    private static let moveLock = Mutex<Void>(())

    @MainActor
    static func copyAttachments(_ providers: [NSItemProvider], into incomingDir: URL, maxConcurrent: Int) async -> Int {
        guard !providers.isEmpty else { return 0 }
        let queue = ShareProviderQueue(providers)
        let workerCount = min(max(1, maxConcurrent), providers.count)

        return await withTaskGroup(of: Int.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    await drainQueue(queue, into: incomingDir)
                }
            }

            var total = 0
            for await count in group {
                total += count
            }
            return total
        }
    }

    @MainActor
    private static func drainQueue(_ queue: ShareProviderQueue, into incomingDir: URL) async -> Int {
        var localCount = 0
        while let provider = queue.next() {
            if await copyAttachment(provider, into: incomingDir) {
                localCount += 1
            }
        }
        return localCount
    }

    private final class ProgressBox: @unchecked Sendable {
        var progress: Progress?
    }

    /// Wraps an `NSItemProvider` progress-returning load call with structured cancellation.
    @MainActor
    private static func loadWithCancellation<T: Sendable>(
        _ start: (@escaping @Sendable (T) -> Void) -> Progress?
    ) async -> T {
        let progressBox = Mutex(ProgressBox())
        let cancelled = Mutex(false)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumed = Mutex(false)
                let resumeOnce: @Sendable (T) -> Void = { value in
                    let shouldResume = resumed.withLock { flag -> Bool in
                        guard !flag else { return false }
                        flag = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: value)
                    }
                }
                let progress = start(resumeOnce)
                let shouldCancelNow = progressBox.withLock { box -> Bool in
                    box.progress = progress
                    return cancelled.withLock { $0 }
                }
                if shouldCancelNow {
                    progress?.cancel()
                }
            }
        } onCancel: {
            let progress = progressBox.withLock { box -> Progress? in
                cancelled.withLock { $0 = true }
                return box.progress
            }
            progress?.cancel()
        }
    }

    @MainActor
    static func copyAttachment(_ provider: NSItemProvider, into incomingDir: URL) async -> Bool {
        guard !Task.isCancelled else { return false }
        let suggestedName = provider.suggestedName

        if let mediaType = preferredMediaTypeIdentifier(for: provider) {
            return await loadWithCancellation { resumeOnce in
                provider.loadFileRepresentation(forTypeIdentifier: mediaType) { tempURL, _ in
                    guard let tempURL else {
                        resumeOnce(false)
                        return
                    }
                    let filename = buildFilename(tempURL: tempURL, suggestedName: suggestedName)
                    guard SupportedMediaFormat(url: tempURL) != nil
                            || SupportedMediaFormat(fileExtension: (filename as NSString).pathExtension) != nil else {
                        resumeOnce(false)
                        return
                    }
                    let ok = atomicStageAndMove(from: tempURL, filename: filename, into: incomingDir)
                    resumeOnce(ok)
                }
            }
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            return await loadWithCancellation { resumeOnce in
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
                        resumeOnce(false)
                        return
                    }

                    let accessed = fileURL.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            fileURL.stopAccessingSecurityScopedResource()
                        }
                    }

                    let filename = buildFilename(tempURL: fileURL, suggestedName: suggestedName)
                    guard SupportedMediaFormat(url: fileURL) != nil
                            || SupportedMediaFormat(fileExtension: (filename as NSString).pathExtension) != nil else {
                        resumeOnce(false)
                        return
                    }
                    let ok = atomicStageAndMove(from: fileURL, filename: filename, into: incomingDir)
                    resumeOnce(ok)
                }
                return nil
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

        return moveLock.withLock { _ in
            do {
                if case .moved = try FileStagingSupport.moveToUniqueDestination(
                    from: stagingURL,
                    in: incomingDir,
                    preferredFilename: filename,
                    fileManager: fm
                ) {
                    return true
                }
            } catch {
                // Fall through to staging cleanup.
            }
            try? fm.removeItem(at: stagingURL)
            return false
        }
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

        return FileStagingSupport.sanitizeFilename(rawName)
    }
}
