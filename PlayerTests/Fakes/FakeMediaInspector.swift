import Foundation
import Synchronization
@testable import Player

final class FakeMediaInspector: MediaInspectorProtocol, Sendable {
    private struct State {
        var resultsByFilename: [String: Result<MediaMetadata, Error>] = [:]
        var defaultResult: Result<MediaMetadata, Error> = .success(MediaMetadata(duration: 120, isVideo: false))
        var inspectedURLs: [URL] = []
    }

    private let state = Mutex(State())

    var inspectedURLs: [URL] {
        state.withLock { $0.inspectedURLs }
    }

    func setResult(_ result: Result<MediaMetadata, Error>, forFilename filename: String) {
        state.withLock { $0.resultsByFilename[filename] = result }
    }

    func setDefaultResult(_ result: Result<MediaMetadata, Error>) {
        state.withLock { $0.defaultResult = result }
    }

    func inspect(url: URL) async throws -> MediaMetadata {
        let result: Result<MediaMetadata, Error> = state.withLock {
            $0.inspectedURLs.append(url)
            return $0.resultsByFilename[url.lastPathComponent] ?? $0.defaultResult
        }
        return try result.get()
    }
}
