import Darwin
import Foundation

enum UniqueMoveOutcome: Equatable, Sendable {
    case moved(String)
    case crossDevice
}

enum FileStagingSupport {
    /// Sanitizes a filename to a single non-hidden path component safe for `Documents/` or `Incoming/`.
    static func sanitizeFilename(_ raw: String) -> String {
        let lastComponent = (raw as NSString).lastPathComponent
        let replaced = lastComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedDots = String(replaced.drop(while: { $0 == "." }))
        if strippedDots.isEmpty || strippedDots == "." || strippedDots == ".." {
            return UUID().uuidString
        }
        return strippedDots
    }

    /// Atomically moves `sourceURL` into `directory` under `preferredFilename`, appending ` 2`..` 1000` on collision.
    /// Returns `.crossDevice` if `EXDEV` occurs so the caller can stage on the destination volume first.
    static func moveToUniqueDestination(
        from sourceURL: URL,
        in directory: URL,
        preferredFilename: String,
        fileManager: FileManager = .default
    ) throws -> UniqueMoveOutcome {
        let baseURL = directory.appendingPathComponent(preferredFilename)
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension

        var attempt = 1
        while attempt <= 1000 {
            let candidateName: String
            if attempt == 1 {
                candidateName = preferredFilename
            } else {
                candidateName = ext.isEmpty ? "\(stem) \(attempt)" : "\(stem) \(attempt).\(ext)"
            }
            let destinationURL = directory.appendingPathComponent(candidateName)

            do {
                try fileManager.moveItem(at: sourceURL, to: destinationURL)
                return .moved(candidateName)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                attempt += 1
                continue
            } catch let error as NSError where isCrossDeviceError(error) {
                return .crossDevice
            }
        }
        throw CocoaError(.fileWriteUnknown)
    }

    static func isCrossDeviceError(_ error: NSError) -> Bool {
        if error.domain == NSPOSIXErrorDomain && error.code == Int(EXDEV) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isCrossDeviceError(underlying)
        }
        return false
    }
}
