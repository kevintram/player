import PhotosUI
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

            let providers = results.map(\.itemProvider)
            let service = self.importService

            Task { @MainActor in
                let (stagedURLs, stagingFailures) = await PhotoStagingHelper.stagePickedVideos(
                    providers: providers,
                    into: stagingDir
                )
                let importResult = await service.importFiles(urls: stagedURLs)
                try? FileManager.default.removeItem(at: stagingDir)

                let combined = ImportBatchResult(
                    importedIDs: importResult.importedIDs,
                    skippedDuplicates: importResult.skippedDuplicates,
                    failures: stagingFailures + importResult.failures
                )
                completion?(combined)
            }
        }
    }
}

/// Helper whose file-copy routines are `nonisolated` so `NSItemProvider` XPC callbacks never touch `@MainActor`.
private enum PhotoStagingHelper {
    @MainActor
    static func stagePickedVideos(
        providers: [NSItemProvider],
        into stagingDir: URL
    ) async -> ([URL], [ImportFailure]) {
        var stagedURLs: [URL] = []
        var failures: [ImportFailure] = []

        for (index, provider) in providers.enumerated() {
            let suggestedName = provider.suggestedName ?? "Video \(index + 1)"
            let typeID = provider.registeredTypeIdentifiers.first { id in
                UTType(id)?.conforms(to: .movie) == true
            } ?? UTType.movie.identifier

            let staged: Result<URL, Error> = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: typeID) { tempURL, error in
                    let result = copyFromTempURL(
                        tempURL: tempURL,
                        error: error,
                        suggestedName: suggestedName,
                        stagingDir: stagingDir
                    )
                    continuation.resume(returning: result)
                }
            }

            switch staged {
            case .success(let url):
                stagedURLs.append(url)
            case .failure(let error):
                failures.append(
                    ImportFailure(
                        filename: suggestedName,
                        reason: ImportFailureReason.from(error)
                    )
                )
            }
        }

        return (stagedURLs, failures)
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
        let destination = uniqueURL(in: stagingDir, filename: filename)
        do {
            try FileManager.default.copyItem(at: tempURL, to: destination)
            return .success(destination)
        } catch {
            return .failure(error)
        }
    }

    private static func buildFilename(suggestedName: String, tempURL: URL) -> String {
        let ext = tempURL.pathExtension.isEmpty ? "mov" : tempURL.pathExtension
        let suggestedExt = (suggestedName as NSString).pathExtension
        let rawName: String
        if !suggestedExt.isEmpty && SupportedMediaFormat(fileExtension: suggestedExt) != nil {
            rawName = suggestedName
        } else {
            rawName = "\(suggestedName).\(ext)"
        }
        return LocalFileStore.sanitizeFilename(rawName)
    }

    private static func uniqueURL(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let first = directory.appendingPathComponent(filename)
        if !fm.fileExists(atPath: first.path) {
            return first
        }
        let stem = first.deletingPathExtension().lastPathComponent
        let ext = first.pathExtension
        var counter = 2
        while true {
            let candidate = directory.appendingPathComponent("\(stem) \(counter).\(ext)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }
}
