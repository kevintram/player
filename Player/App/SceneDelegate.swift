import os
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var environment: AppEnvironment?
    private var rootTabBarController: RootTabBarController?
    private var coldLaunchSignpost: OSSignpostIntervalState?
    private var foregroundSyncTask: Task<Void, Never>?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        endColdLaunchSignpostIfNeeded()
        coldLaunchSignpost = PerformanceSignposts.begin(PerformanceSignposts.coldLaunchTTI)

        let env: AppEnvironment
        if let appDelegate = UIApplication.shared.delegate as? AppDelegate {
            env = appDelegate.environment
        } else {
            do {
                env = try AppEnvironment.live()
            } catch {
                fatalError("Failed to initialize AppEnvironment: \(error)")
            }
        }
        self.environment = env

        let cleanupCutoff = Date()
        let fileStore = env.fileStore
        Task.detached(priority: .utility) {
            ImportCoordinator.cleanStalePhotoStagingDirectories(olderThan: cleanupCutoff)
            fileStore.cleanStaleStagingFiles(olderThan: cleanupCutoff)
        }

        let root = RootTabBarController(environment: env)
        root.libraryViewController.onFirstLibraryRender = { [weak self] in
            self?.endColdLaunchSignpostIfNeeded()
        }
        self.rootTabBarController = root

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window

        let launchURLs = connectionOptions.urlContexts.map(\.url)
        if !launchURLs.isEmpty {
            root.importExternalURLs(launchURLs)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        let urls = URLContexts.map(\.url)
        guard !urls.isEmpty else { return }
        rootTabBarController?.importExternalURLs(urls)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        rootTabBarController?.handleWillEnterForeground()
        guard let env = environment else { return }
        foregroundSyncTask?.cancel()
        foregroundSyncTask = Task { @MainActor [weak self] in
            await PerformanceSignposts.measureAsync(PerformanceSignposts.foregroundSync) {
                let result = await env.librarySync.sync()
                guard !Task.isCancelled else { return }
                if result.hasChanges {
                    async let libraryReload: Void = env.libraryStore.reload()
                    async let queueReload: Void = env.queueStore.reload()
                    _ = await (libraryReload, queueReload)
                }
                guard !Task.isCancelled else { return }
                self?.rootTabBarController?.handleSyncResult(result)
            }
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        foregroundSyncTask?.cancel()
        foregroundSyncTask = nil
        endColdLaunchSignpostIfNeeded()
    }

    private func endColdLaunchSignpostIfNeeded() {
        if let state = coldLaunchSignpost {
            PerformanceSignposts.end(PerformanceSignposts.coldLaunchTTI, state)
            coldLaunchSignpost = nil
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        environment?.playbackController.handleWillResignActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        rootTabBarController?.handleDidEnterBackground()
        environment?.playbackController.handleBackgroundTransition()
    }
}
