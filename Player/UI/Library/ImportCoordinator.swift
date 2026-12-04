import PhotosUI
import Synchronization
import UIKit
import UniformTypeIdentifiers

@MainActor
final class ImportCoordinator: NSObject {
    private let importService: ImportService
    private weak var presenter: UIViewController?
    private var onBatchCompleted: ((ImportBatchResult) -> Void)?

    init(importService: ImportService, presenter: UIViewController) {
        self.importService = importService
        self.presenter = presenter
        super.init()
    }

    nonisolated static func cleanStalePhotoStagingDirectories(olderThan cutoff: Date = Date()) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey]
        guard let entries = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: keys) else { return }
        for url in entries where url.lastPathComponent.hasPrefix("player-photos-") {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let timestamp = values?.contentModificationDate ?? values?.creationDate
            if let timestamp, timestamp >= cutoff {
                continue
            }
            try? fm.removeItem(at: url)
        }
    }

    func presentFilesPicker(onBatchCompleted: @escaping (ImportBatchResult) -> Void) {
        guard let presenter, presenter.presentedViewController == nil else { return }
        self.onBatchCompleted = onBatchCompleted
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: SupportedMediaFormat.documentPickerContentTypes,
            asCopy: false
        )
        picker.allowsMultipleSelection = true
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    func presentPhotosPicker(onBatchCompleted: @escaping (ImportBatchResult) -> Void) {
        guard let presenter, presenter.presentedViewController == nil else { return }
        self.onBatchCompleted = onBatchCompleted
        var configuration = PHPickerConfiguration()
        configuration.filter = .videos
        configuration.selectionLimit = 0
        configuration.preferredAssetRepresentationMode = .current

        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    private func runBatchImport(urls: [URL], completion: ((ImportBatchResult) -> Void)?) {
        guard !urls.isEmpty else { return }
        let service = self.importService
        Task { @MainActor in
            let result = await service.importFiles(urls: urls)
            completion?(result)
        }
    }
}

extension ImportCoordinator: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let completion = self.onBatchCompleted
        self.onBatchCompleted = nil
        runBatchImport(urls: urls, completion: completion)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        self.onBatchCompleted = nil
    }
}

extension ImportCoordinator: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let completion = self.onBatchCompleted
        self.onBatchCompleted = nil

        picker.dismiss(animated: true) { [weak self] in
            guard let self, !results.isEmpty else { return }

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("player-photos-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            } catch {
                let failures = results.enumerated().map { idx, item in
                    ImportFailure(
                        filename: item.itemProvider.suggestedName ?? "Video \(idx + 1)",
                        reason: ImportFailureReason.from(error)
                    )
                }
                completion?(ImportBatchResult(importedIDs: [], skippedDuplicates: 0, failures: failures))
                return
            }

            let sources = PhotoStagingHelper.makeDeferredSources(
                from: results,
                stagingDir: stagingDir
            )
            let service = self.importService

            Task { @MainActor in
                defer {
                    try? FileManager.default.removeItem(at: stagingDir)
                }
                let importResult = await service.importDeferredSources(sources)
                completion?(importResult)
            }
        }
    }
}

/// Holds a non-Sendable `NSItemProvider` on `@MainActor` so it can cross into `@Sendable` deferred-import closures safely.
@MainActor
private final class MainActorProviderBox {
    let provider: NSItemProvider
    init(_ provider: NSItemProvider) {
        self.provider = provider
    }
}

/// Helper whose file-copy routines are `nonisolated` so `NSItemProvider` XPC callbacks never touch `@MainActor`.
internal enum PhotoStagingHelper {
    @MainActor
    static func makeDeferredSources(
        from results: [PHPickerResult],
        stagingDir: URL
    ) -> [DeferredImportSource] {
        results.enumerated().map { index, result in
            let provider = result.itemProvider
            let suggestedName = normalizedSuggestedName(provider.suggestedName, fallbackIndex: index + 1)
            let typeID = provider.registeredTypeIdentifiers.first { id in
                UTType(id)?.conforms(to: .movie) == true
            } ?? UTType.movie.identifier
            let initialFormat = inferredVideoFormat(
                suggestedName: suggestedName,
                typeIdentifier: typeID
            )
            let fallbackTitle = cleanFallbackTitle(from: suggestedName)
            let providerBox = MainActorProviderBox(provider)

            return DeferredImportSource(
                suggestedFilename: suggestedName,
                format: initialFormat,
                fallbackTitle: fallbackTitle
            ) { onProgress in
                try await exportPickedVideo(
                    providerBox: providerBox,
                    typeID: typeID,
                    suggestedName: suggestedName,
                    stagingDir: stagingDir,
                    onProgress: onProgress
                )
            }
        }
    }

    private struct ExportState {
        var progress: Progress?
        var observation: NSKeyValueObservation?
        var completed = false
        var resumed = false
        var cancelled = false
    }

    private nonisolated static func exportPickedVideo(
        providerBox: MainActorProviderBox,
        typeID: String,
        suggestedName: String,
        stagingDir: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let exportState = Mutex(ExportState())

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                func resumeOnce(with result: Result<URL, Error>) {
                    let shouldResume = exportState.withLock { state -> Bool in
                        guard !state.resumed else { return false }
                        state.resumed = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(with: result)
                    }
                }

                Task { @MainActor in
                    let alreadyCancelled = exportState.withLock { state -> Bool in
                        if state.cancelled {
                            state.completed = true
                            return true
                        }
                        return false
                    }
                    if alreadyCancelled {
                        resumeOnce(with: .failure(CancellationError()))
                        return
                    }

                    let provider = providerBox.provider
                    let progress = provider.loadFileRepresentation(forTypeIdentifier: typeID) { tempURL, error in
                        let (observation, cancelledBeforeCopy) = exportState.withLock { state -> (NSKeyValueObservation?, Bool) in
                            state.completed = true
                            let obs = state.observation
                            state.observation = nil
                            return (obs, state.cancelled)
                        }
                        observation?.invalidate()

                        if cancelledBeforeCopy {
                            resumeOnce(with: .failure(CancellationError()))
                            return
                        }

                        let result = copyFromTempURL(
                            tempURL: tempURL,
                            error: error,
                            suggestedName: suggestedName,
                            stagingDir: stagingDir
                        )
                        if exportState.withLock({ $0.cancelled }) {
                            if case .success(let stagedURL) = result {
                                try? FileManager.default.removeItem(at: stagedURL.deletingLastPathComponent())
                            }
                            resumeOnce(with: .failure(CancellationError()))
                            return
                        }
                        resumeOnce(with: result)
                    }

                    let observation = progress.observe(\.fractionCompleted, options: [.new]) { observed, _ in
                        let active = exportState.withLock { !$0.completed && !$0.cancelled }
                        guard active else { return }
                        onProgress(observed.fractionCompleted)
                    }

                    let (completedAlready, shouldCancelNow) = exportState.withLock { state -> (Bool, Bool) in
                        if state.completed {
                            return (true, false)
                        }
                        state.progress = progress
                        state.observation = observation
                        return (false, state.cancelled)
                    }
                    if completedAlready {
                        observation.invalidate()
                    } else if shouldCancelNow {
                        progress.cancel()
                    }
                }
            }
        } onCancel: {
            let progressToCancel = exportState.withLock { state -> Progress? in
                state.cancelled = true
                return state.progress
            }
            progressToCancel?.cancel()
        }
    }

    nonisolated private static func copyFromTempURL(
        tempURL: URL?,
        error: Error?,
        suggestedName: String,
        stagingDir: URL
    ) -> Result<URL, Error> {
        if let error {
            return .failure(error)
        }
        guard let tempURL else {
            return .failure(FileStoreError.unreadableFile(suggestedName))
        }
        let filename = buildFilename(suggestedName: suggestedName, tempURL: tempURL)
        // Give each concurrent export its own subdirectory so identical suggestedNames never collide.
        let itemDir = stagingDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = itemDir.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: tempURL, to: destination)
            return .success(destination)
        } catch {
            try? FileManager.default.removeItem(at: itemDir)
            return .failure(error)
        }
    }

    nonisolated static func normalizedSuggestedName(_ raw: String?, fallbackIndex: Int) -> String {
        guard let raw else { return "Video \(fallbackIndex)" }
        let trimmed = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedDots = String(trimmed.drop(while: { $0 == "." }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if strippedDots.isEmpty || strippedDots == "." || strippedDots == ".." {
            return "Video \(fallbackIndex)"
        }
        return strippedDots
    }

    nonisolated static func inferredVideoFormat(suggestedName: String, typeIdentifier: String) -> SupportedMediaFormat {
        let suggestedExt = (suggestedName as NSString).pathExtension
        if !suggestedExt.isEmpty, let matched = SupportedMediaFormat(fileExtension: suggestedExt), matched.isVideo {
            return matched
        }
        if let utType = UTType(typeIdentifier) {
            if utType.conforms(to: .mpeg4Movie) {
                return .mp4
            }
            if utType.conforms(to: .quickTimeMovie) {
                return .mov
            }
        }
        return .mov
    }

    nonisolated static func cleanFallbackTitle(from suggestedName: String) -> String {
        let ext = (suggestedName as NSString).pathExtension
        if !ext.isEmpty && SupportedMediaFormat(fileExtension: ext) != nil {
            let stem = (suggestedName as NSString).deletingPathExtension
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stem.isEmpty {
                return stem
            }
        }
        return suggestedName
    }

    nonisolated static func buildFilename(suggestedName: String, tempURL: URL) -> String {
        let ext = tempURL.pathExtension.isEmpty ? "mov" : tempURL.pathExtension
        let safeSuggested = normalizedSuggestedName(suggestedName, fallbackIndex: 1)
        let suggestedExt = (safeSuggested as NSString).pathExtension
        let rawName: String
        if !suggestedExt.isEmpty && SupportedMediaFormat(fileExtension: suggestedExt) != nil {
            rawName = safeSuggested
        } else {
            rawName = "\(safeSuggested).\(ext)"
        }
        return LocalFileStore.sanitizeFilename(rawName)
    }
}
