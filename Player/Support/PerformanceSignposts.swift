import os

enum PerformanceSignposts {
    static let signposter = OSSignposter(
        subsystem: "com.kevintram.player",
        category: "Performance"
    )

    static let coldLaunchTTI: StaticString = "ColdLaunchTTI"
    static let foregroundSync: StaticString = "ForegroundSync"
    static let libraryReload: StaticString = "LibraryReload"
    static let searchQuery: StaticString = "SearchQuery"
    static let tapToPlay: StaticString = "TapToPlay"
    static let playerOpen: StaticString = "PlayerOpen"
    static let playbackSeek: StaticString = "PlaybackSeek"
    static let backdropRender: StaticString = "BackdropRender"
    static let batchImport: StaticString = "BatchImport"

    static func begin(_ name: StaticString) -> OSSignpostIntervalState {
        let id = signposter.makeSignpostID()
        return signposter.beginInterval(name, id: id)
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState) {
        signposter.endInterval(name, state)
    }

    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = begin(name)
        defer { end(name, state) }
        return try body()
    }

    static func measureAsync<T>(
        _ name: StaticString,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let state = begin(name)
        defer { end(name, state) }
        return try await body()
    }
}
