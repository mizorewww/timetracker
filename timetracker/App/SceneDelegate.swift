import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var coordinator: SceneCoordinator?

    func scene(
        _ scene: UIScene,
        willConnectTo _: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let coordinator = SceneCoordinator()
        self.coordinator = coordinator
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = coordinator.rootViewController
        self.window = window
        window.makeKeyAndVisible()
        coordinator.start()
        open(connectionOptions.urlContexts)
    }

    func scene(_: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        open(contexts)
    }

    func sceneDidBecomeActive(_: UIScene) {
        coordinator?.setActive(true)
    }

    func sceneWillResignActive(_: UIScene) {
        coordinator?.setActive(false)
    }

    func sceneDidDisconnect(_: UIScene) {
        coordinator?.stop()
        coordinator = nil
    }

    private func open(_ contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            coordinator?.open(context.url)
        }
    }
}
