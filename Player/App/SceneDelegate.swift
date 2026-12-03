import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var environment: AppEnvironment?
    private var rootTabBarController: RootTabBarController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let env: AppEnvironment
        do {
            env = try AppEnvironment.live()
        } catch {
            fatalError("Failed to initialize AppEnvironment: \(error)")
        }
        self.environment = env

        ImportCoordinator.cleanStalePhotoStagingDirectories()

        let root = RootTabBarController(environment: env)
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
        Task { @MainActor [weak self] in
            let result = await env.librarySync.sync()
            await env.libraryStore.reload()
            await env.queueStore.reload()
            self?.rootTabBarController?.handleSyncResult(result)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        environment?.playbackController.handleBackgroundTransition()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        rootTabBarController?.handleDidEnterBackground()
        environment?.playbackController.handleBackgroundTransition()
    }
}
