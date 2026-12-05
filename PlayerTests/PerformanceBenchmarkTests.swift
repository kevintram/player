import AVFoundation
import Foundation
import SwiftData
import Synchronization
import UIKit
import XCTest
@testable import Player

@MainActor
private final class NoOpAudioSession: AudioSessionManaging {
    var onShouldPause: (@MainActor () -> Void)?
    var onShouldResume: (@MainActor () -> Void)?
    var isCurrentlyPlaying: (@MainActor () -> Bool)?
    func configureForMedia(isVideo: Bool) async {}
    func activateForPlayback(isVideo: Bool) async -> Bool { true }
    func handleInterruption(type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions) {}
    func handleRouteChange(reason: AVAudioSession.RouteChangeReason) {}
    func handleMediaServicesReset() {}
}

@MainActor
private final class NoOpNowPlaying: NowPlayingManaging {
    func bind(to playbackController: PlaybackController) {}
    func update(item: MediaItemRecord?, isPlaying: Bool, position: Double, duration: Double, rate: Double) {}
}

@MainActor
final class PerformanceBenchmarkTests: XCTestCase {
    private static let itemCount = 1_000

    private func makeDiskStoreContainer(count: Int = itemCount) throws -> (ModelContainer, [UUID], URL) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("player-bench-\(UUID().uuidString)", isDirectory: true)
        let container = try Persistence.makeModelContainer(inMemory: false, applicationSupportURL: tempDir)
        let context = ModelContext(container)
        context.autosaveEnabled = false

        let titles = [
            "Café Conversations on Systems Architecture",
            "Designing Calm Technology — Part",
            "Swift Concurrency Deep Dive Episode",
            "Recorded Lecture: Distributed Consensus",
            "Field Recording — Rain in Kyoto",
            "Keynote Walkthrough & Product Review",
            "Interview with Principal Graphics Engineer",
            "Audiobook Chapter"
        ]

        var ids: [UUID] = []
        ids.reserveCapacity(count)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        for idx in 0..<count {
            let id = UUID()
            ids.append(id)
            let isVideo = idx % 3 == 0
            let title = "\(titles[idx % titles.count]) #\(idx + 1)"
            let lastPlayed: Date? = (idx % 10 == 0)
                ? baseDate.addingTimeInterval(Double(idx) * 30)
                : nil
            let item = MediaItem(
                id: id,
                relativePath: isVideo ? "video-\(idx).mp4" : "audio-\(idx).m4a",
                fingerprint: "fp-bench-\(idx)",
                title: title,
                format: isVideo ? "MP4" : "M4A",
                isVideo: isVideo,
                duration: Double(300 + (idx % 3600)),
                position: Double(idx % 200),
                isPlayed: idx % 17 == 0,
                artworkFile: nil,
                dateAdded: baseDate.addingTimeInterval(Double(idx) * 60),
                lastPlayedAt: lastPlayed
            )
            context.insert(item)
        }
        try context.save()
        return (container, ids, tempDir)
    }

    private func makeSampleArtwork(size: CGSize = CGSize(width: 600, height: 600)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            UIColor(red: 0.85, green: 0.32, blue: 0.24, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.14, green: 0.28, blue: 0.65, alpha: 1).setFill()
            ctx.fill(CGRect(x: 80, y: 80, width: size.width - 160, height: size.height - 160))
        }
    }

    private func makeIsolatedEnvironment(
        container: ModelContainer,
        fileStore: FakeFileStore = FakeFileStore(),
        clock: FakeClock = FakeClock(now: Date(timeIntervalSince1970: 10_000))
    ) throws -> (AppEnvironment, String) {
        let suiteName = "com.kevintram.player.bench.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let env = AppEnvironment(
            modelContainer: container,
            fileStore: fileStore,
            mediaInspector: FakeMediaInspector(),
            clock: clock,
            settings: SettingsStore(userDefaults: defaults),
            audioSession: NoOpAudioSession(),
            nowPlaying: NoOpNowPlaying()
        )
        return (env, suiteName)
    }

    func testBenchmark_FetchAll1000LibraryRecords() async throws {
        let (container, _, tempDir) = try makeDiskStoreContainer()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dataActor = LibraryDataActor(modelContainer: container)

        let warmup = try await dataActor.fetchAllLibraryRecords()
        XCTAssertEqual(warmup.count, Self.itemCount)

        let iterations = 10
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            for _ in 0..<iterations {
                let records = try await dataActor.fetchAllLibraryRecords()
                XCTAssertEqual(records.count, Self.itemCount)
            }
        }
        let avgMs = elapsed.milliseconds / Double(iterations)
        print(String(format: "[BENCH] FetchAll1000LibraryRecords: %.2f ms/iter (%d iters)", avgMs, iterations))
    }

    func testBenchmark_ItemByIDLookup1000Items() async throws {
        let (container, ids, tempDir) = try makeDiskStoreContainer()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: ArtworkLoader(fileStore: fileStore))
        await store.reload()
        XCTAssertEqual(store.items.count, Self.itemCount)

        // Warm once
        _ = store.item(withID: ids[0])

        let clock = ContinuousClock()
        var found = 0
        let elapsed = clock.measure {
            for id in ids {
                if store.item(withID: id) != nil {
                    found += 1
                }
            }
        }
        XCTAssertEqual(found, Self.itemCount)
        print(String(format: "[BENCH] ItemByIDLookup1000Items (1000 lookups): %.2f ms", elapsed.milliseconds))
    }

    func testBenchmark_SearchKeystrokes1000Items() async throws {
        let (container, _, tempDir) = try makeDiskStoreContainer()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: ArtworkLoader(fileStore: fileStore))
        await store.reload()

        let queries = [
            "c", "ca", "caf", "cafe", "cafe ", "cafe c", "cafe co", "cafe con",
            "d", "de", "des", "desi", "desig", "design", "designi", "designin",
            "s", "sw", "swi", "swift"
        ]

        // Warm once
        _ = store.items(matching: "cafe")

        let clock = ContinuousClock()
        var totalMatches = 0
        let elapsed = clock.measure {
            for query in queries {
                totalMatches += store.items(matching: query).count
            }
        }
        XCTAssertGreaterThan(totalMatches, 0)
        let avgMs = elapsed.milliseconds / Double(queries.count)
        print(String(format: "[BENCH] SearchKeystrokes1000Items: %.2f ms/keystroke (total %.2f ms for %d queries)", avgMs, elapsed.milliseconds, queries.count))
    }

    func testBenchmark_FilteredAndRecentlyPlayed1000Items() async throws {
        let (container, _, tempDir) = try makeDiskStoreContainer()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileStore = FakeFileStore()
        let dataActor = LibraryDataActor(modelContainer: container)
        let store = LibraryStore(dataActor: dataActor, fileStore: fileStore, artworkLoader: ArtworkLoader(fileStore: fileStore))
        await store.reload()
        store.filter = .audio

        // Warm once
        _ = store.filteredItems
        _ = store.recentlyPlayed(limit: 3)

        let iterations = 100
        let clock = ContinuousClock()
        var checksum = 0
        let elapsed = clock.measure {
            for _ in 0..<iterations {
                checksum += store.filteredItems.count
                checksum += store.recentlyPlayed(limit: 3).count
            }
        }
        XCTAssertGreaterThan(checksum, 0)
        print(String(format: "[BENCH] FilteredAndRecentlyPlayed1000Items (%d reads): %.2f ms", iterations, elapsed.milliseconds))
    }

    func testBenchmark_PlayerInitAndBackdropRender() throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let (env, suiteName) = try makeIsolatedEnvironment(container: container)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let track = MediaItemRecord(
            id: UUID(),
            relativePath: "sample.m4a",
            fingerprint: "fp-sample",
            title: "Sample Audio Episode",
            format: "M4A",
            isVideo: false,
            duration: 3600,
            position: 420,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: Date()
        )
        env.playbackController.load(track, autoplay: false, savePrevious: false)

        let sampleArt = makeSampleArtwork()

        // Warm CoreImage filter compilation once
        XCTAssertNotNil(PlayerViewController.makeBackdrop(from: sampleArt))

        let initIterations = 5
        let perfClock = ContinuousClock()
        let initElapsed = perfClock.measure {
            for _ in 0..<initIterations {
                let vc = PlayerViewController(environment: env)
                vc.loadViewIfNeeded()
                vc.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
                vc.updateProperties()
                vc.view.layoutIfNeeded()
            }
        }
        print(String(format: "[BENCH] PlayerVCInitAndRender: %.2f ms/open (%d opens)", initElapsed.milliseconds / Double(initIterations), initIterations))

        let backdropIterations = 5
        let backdropElapsed = perfClock.measure {
            for _ in 0..<backdropIterations {
                let rendered = PlayerViewController.makeBackdrop(from: sampleArt)
                XCTAssertNotNil(rendered)
            }
        }
        print(String(format: "[BENCH] AmbientBackdropRender600px (warm): %.2f ms/render (%d renders)", backdropElapsed.milliseconds / Double(backdropIterations), backdropIterations))

        // Measure 480 consecutive 120Hz scrubbing ticks (4 seconds of continuous scrubbing at 1.5x speed).
        env.playbackController.setSpeed(1.5)
        let scrubVC = PlayerViewController(environment: env)
        scrubVC.loadViewIfNeeded()
        scrubVC.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        scrubVC.updateProperties()
        scrubVC.view.layoutIfNeeded()

        let scrubTicks = 480
        let scrubElapsed = perfClock.measure {
            for tick in 0..<scrubTicks {
                env.playbackController.previewScrub(to: Double(tick + 1) * 2.5)
                scrubVC.updateProperties()
                scrubVC.view.layoutIfNeeded()
            }
        }
        XCTAssertEqual(env.playbackController.position, Double(scrubTicks) * 2.5, accuracy: 0.01)
        print(String(format: "[BENCH] PlayerScrub480Ticks: %.2f ms total (%.3f ms/tick)", scrubElapsed.milliseconds, scrubElapsed.milliseconds / Double(scrubTicks)))
    }

    func testPlayerOpenDefersRoutePickerAndStaysFast() throws {
        let container = try Persistence.makeModelContainer(inMemory: true)
        let (env, suiteName) = try makeIsolatedEnvironment(container: container)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let track = MediaItemRecord(
            id: UUID(),
            relativePath: "sample.m4a",
            fingerprint: "fp-sample-open",
            title: "Sample Audio Episode",
            format: "M4A",
            isVideo: false,
            duration: 1800,
            position: 60,
            isPlayed: false,
            artworkFile: nil,
            dateAdded: Date()
        )
        env.playbackController.load(track, autoplay: false, savePrevious: false)

        // Structural regression guard: AVRoutePickerView must not be constructed on init/viewDidLoad/viewWillAppear,
        // and must be installed once viewDidAppear fires after the presentation transition finishes.
        let vc = PlayerViewController(environment: env)
        XCTAssertNil(vc.toolbarView.routePickerView, "AVRoutePickerView must not be created eagerly in init")
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        vc.beginAppearanceTransition(true, animated: false)
        vc.updateProperties()
        vc.view.layoutIfNeeded()
        XCTAssertNil(vc.toolbarView.routePickerView, "AVRoutePickerView must stay deferred until viewDidAppear")

        vc.endAppearanceTransition()
        let picker = try XCTUnwrap(vc.toolbarView.routePickerView, "AVRoutePickerView must be installed in viewDidAppear")
        XCTAssertTrue(picker.isDescendant(of: vc.toolbarView.airPlayContainer))
        XCTAssertFalse(picker.prioritizesVideoDevices)

        // Latency guard: cold presentation setup (init -> viewDidLoad -> viewWillAppear -> layout) stays fast.
        let iterations = 5
        let perfClock = ContinuousClock()
        let elapsed = perfClock.measure {
            for _ in 0..<iterations {
                let candidate = PlayerViewController(environment: env)
                candidate.loadViewIfNeeded()
                candidate.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
                candidate.beginAppearanceTransition(true, animated: false)
                candidate.updateProperties()
                candidate.view.layoutIfNeeded()
                XCTAssertNil(candidate.toolbarView.routePickerView)
            }
        }
        let averageMs = elapsed.milliseconds / Double(iterations)
        print(String(format: "[BENCH] PlayerOpenCriticalPath: %.2f ms/open (%d opens)", averageMs, iterations))
        XCTAssertLessThan(averageMs, 50.0, "Player open critical path regressed: \(averageMs) ms/open")
    }

    func testBenchmark_PlaybackProgressPersistenceStorm1000Items() async throws {
        let (container, ids, tempDir) = try makeDiskStoreContainer()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fakeClock = FakeClock(now: Date(timeIntervalSince1970: 10_000))
        let (env, suiteName) = try makeIsolatedEnvironment(container: container, clock: fakeClock)
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        await env.libraryStore.reload()
        await env.queueStore.reload()

        let firstItem = try XCTUnwrap(env.libraryStore.item(withID: ids[0]))
        env.playbackController.load(firstItem, autoplay: false, savePrevious: false)
        await env.playbackController.flushPendingPersistence()

        let libraryDidChangeCount = Mutex(0)
        let token = NotificationCenter.default.addObserver(
            forName: .libraryDidChange,
            object: nil,
            queue: .main
        ) { _ in
            libraryDidChangeCount.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let saves = 10
        let perfClock = ContinuousClock()
        let elapsed = await perfClock.measure {
            for i in 1...saves {
                fakeClock.advance(by: 6)
                env.playbackController.previewScrub(to: Double(i * 10))
                env.playbackController.persistCurrentPosition(force: false)
            }
            await env.playbackController.flushPendingPersistence()
            // Drain main-queue notification delivery so the reload count is deterministic.
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                OperationQueue.main.addOperation { cont.resume() }
            }
        }
        let changeCount = libraryDidChangeCount.withLock { $0 }
        XCTAssertEqual(changeCount, 0, "Periodic playback progress saves must not broadcast .libraryDidChange")
        XCTAssertEqual(env.libraryStore.item(withID: ids[0])?.position, 100)
        XCTAssertEqual(env.libraryStore.item(withID: ids[0])?.isPlayed, false)
        let persisted = try await env.dataActor.fetchAllLibraryRecords().first { $0.id == ids[0] }
        XCTAssertEqual(persisted?.position, 100)
        XCTAssertEqual(persisted?.isPlayed, false)
        print(String(format: "[BENCH] PlaybackProgress10SavesOn1000Items: %.2f ms (libraryDidChange notifications: %d)", elapsed.milliseconds, changeCount))
    }

    func testBenchmark_BatchImport50FilesOn1000Existing() async throws {
        let (container, _, tempDir) = try makeDiskStoreContainer(count: Self.itemCount)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileStore = FakeFileStore()
        let inspector = FakeMediaInspector()
        let fakeClock = FakeClock(now: Date(timeIntervalSince1970: 20_000))
        let dataActor = LibraryDataActor(modelContainer: container)

        let notificationCount = Mutex(0)
        let service = ImportService(
            dataActor: dataActor,
            fileStore: fileStore,
            mediaInspector: inspector,
            clock: fakeClock,
            onLibraryChanged: {
                notificationCount.withLock { $0 += 1 }
            }
        )

        var urls: [URL] = []
        for idx in 0..<50 {
            let url = URL(fileURLWithPath: "/source/import-bench-\(idx).mp3")
            fileStore.seedSourceFile(url: url, fingerprint: "fp-import-bench-\(idx)")
            urls.append(url)
        }

        let perfClock = ContinuousClock()
        var batchResult: ImportBatchResult?
        let elapsed = await perfClock.measure {
            batchResult = await service.importFiles(urls: urls)
        }
        XCTAssertEqual(batchResult?.importedIDs.count, 50)
        XCTAssertEqual(batchResult?.skippedDuplicates, 0)
        XCTAssertEqual(batchResult?.failures.count, 0)

        let allRecords = try await dataActor.fetchAllLibraryRecords()
        XCTAssertEqual(allRecords.count, Self.itemCount + 50)
        let notifyCount = notificationCount.withLock { $0 }
        XCTAssertLessThan(notifyCount, 50, "Batch import must coalesce structural notifications instead of broadcasting per progress tick")
        print(String(format: "[BENCH] BatchImport50FilesOn1000Existing: %.2f ms (libraryDidChange notifications: %d)", elapsed.milliseconds, notifyCount))
    }
}

private extension Duration {
    var milliseconds: Double {
        let comps = components
        return Double(comps.seconds) * 1_000.0 + Double(comps.attoseconds) / 1e15
    }
}
