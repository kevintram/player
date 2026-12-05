import Foundation
import SwiftData

extension Notification.Name {
    static let libraryDidChange = Notification.Name("com.kevintram.player.libraryDidChange")
}

@MainActor
final class AppEnvironment {
    let modelContainer: ModelContainer
    let dataActor: LibraryDataActor
    let fileStore: any FileStoreProtocol
    let mediaInspector: any MediaInspectorProtocol
    let clock: any ClockProtocol
    let settings: SettingsStore
    let artworkLoader: ArtworkLoader
    let libraryStore: LibraryStore
    let queueStore: QueueStore
    let audioSession: any AudioSessionManaging
    let nowPlaying: any NowPlayingManaging
    let playbackController: PlaybackController
    let importService: ImportService
    let librarySync: LibrarySync
    private let placeholderContinuation: AsyncStream<ImportPlaceholderEvent>.Continuation
    private var placeholderConsumerTask: Task<Void, Never>?

    init(
        modelContainer: ModelContainer,
        fileStore: any FileStoreProtocol,
        mediaInspector: any MediaInspectorProtocol,
        clock: any ClockProtocol,
        settings: SettingsStore,
        audioSession: (any AudioSessionManaging)? = nil,
        nowPlaying: (any NowPlayingManaging)? = nil
    ) {
        self.modelContainer = modelContainer
        self.fileStore = fileStore
        self.mediaInspector = mediaInspector
        self.clock = clock
        self.settings = settings

        let sharedDataActor = LibraryDataActor(modelContainer: modelContainer)
        self.dataActor = sharedDataActor

        let artworkLoader = ArtworkLoader(fileStore: fileStore)
        self.artworkLoader = artworkLoader

        let libraryStore = LibraryStore(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            artworkLoader: artworkLoader
        )
        self.libraryStore = libraryStore

        let queueStore = QueueStore(dataActor: sharedDataActor)
        self.queueStore = queueStore

        let resolvedAudioSession = audioSession ?? AudioSessionService()
        let resolvedNowPlaying = nowPlaying ?? NowPlayingService(artworkLoader: artworkLoader)
        self.audioSession = resolvedAudioSession
        self.nowPlaying = resolvedNowPlaying

        let playbackController = PlaybackController(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            settings: settings,
            clock: clock,
            queueStore: queueStore
        )
        self.playbackController = playbackController

        resolvedAudioSession.isCurrentlyPlaying = { [weak playbackController] in
            playbackController?.wantsPlayback ?? false
        }
        resolvedAudioSession.onShouldPause = { [weak playbackController] in
            playbackController?.pause()
        }
        resolvedAudioSession.onShouldResume = { [weak playbackController] in
            playbackController?.play()
        }

        resolvedNowPlaying.bind(to: playbackController)

        playbackController.onItemLoaded = { [weak resolvedAudioSession] isVideo in
            Task { @MainActor [weak resolvedAudioSession] in
                await resolvedAudioSession?.configureForMedia(isVideo: isVideo)
            }
        }
        playbackController.onBeforePlay = { [weak resolvedAudioSession] isVideo in
            guard let resolvedAudioSession else { return true }
            return await resolvedAudioSession.activateForPlayback(isVideo: isVideo)
        }
        playbackController.onPlaybackStateChanged = { [weak playbackController, weak resolvedNowPlaying] in
            guard let playbackController else { return }
            resolvedNowPlaying?.update(
                item: playbackController.currentItem,
                isPlaying: playbackController.isPlaying,
                position: playbackController.position,
                duration: playbackController.duration,
                rate: playbackController.rate
            )
        }

        playbackController.onItemMetadataChanged = { [weak libraryStore, weak queueStore] id, position, isPlayed, lastPlayedAt in
            libraryStore?.applyPlaybackPatch(
                id: id,
                position: position,
                isPlayed: isPlayed,
                lastPlayedAt: lastPlayedAt
            )
            queueStore?.applyPlaybackPatch(
                id: id,
                position: position,
                isPlayed: isPlayed,
                lastPlayedAt: lastPlayedAt
            )
        }

        libraryStore.beforeReload = { [weak playbackController] in
            await playbackController?.flushPendingPersistence()
        }
        queueStore.beforeReload = { [weak playbackController] in
            await playbackController?.flushPendingPersistence()
        }

        libraryStore.onItemDeleted = { [weak playbackController, weak queueStore] id in
            playbackController?.handleItemDeleted(id: id)
            Task { @MainActor in
                await queueStore?.reload()
            }
        }

        let notifyChange: @Sendable () -> Void = {
            Task { @MainActor in
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            }
        }

        let (placeholderStream, placeholderContinuation) = AsyncStream<ImportPlaceholderEvent>.makeStream()
        self.placeholderContinuation = placeholderContinuation

        let importService = ImportService(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            mediaInspector: mediaInspector,
            clock: clock,
            onLibraryChanged: notifyChange,
            onPlaceholderEvent: { event in
                placeholderContinuation.yield(event)
            }
        )
        self.importService = importService
        self.librarySync = LibrarySync(
            dataActor: sharedDataActor,
            fileStore: fileStore,
            importService: importService,
            clock: clock,
            onLibraryChanged: notifyChange
        )
        self.placeholderConsumerTask = Task(priority: .userInitiated) { @MainActor [weak libraryStore] in
            for await event in placeholderStream {
                libraryStore?.applyPlaceholderEvent(event)
            }
        }
    }

    isolated deinit {
        placeholderContinuation.finish()
        placeholderConsumerTask?.cancel()
    }

    static func live() throws -> AppEnvironment {
        let container = try Persistence.makeModelContainer()
        let fileStore = try LocalFileStore.live()
        let inspector = AVFoundationMediaInspector()
        let clock = SystemClock()
        let settings = SettingsStore()
        return AppEnvironment(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: clock,
            settings: settings
        )
    }
}
