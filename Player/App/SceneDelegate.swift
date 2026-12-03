import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private(set) var environment: AppEnvironment?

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

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = PlaceholderRootViewController(environment: env)
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard let env = environment else { return }
        Task {
            _ = await env.librarySync.sync()
        }
    }
}
