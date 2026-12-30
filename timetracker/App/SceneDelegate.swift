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
        connect(to: windowScene)
        open(connectionOptions.urlContexts)
    }

    func connect(to windowScene: UIWindowScene) {
        let window = UIWindow(windowScene: windowScene)
        // UIKit would ask about the field with the caret alone, and stop at its redo.
        UIApplication.shared.applicationSupportsShakeToEdit = false
        if let undoManager = window.undoManager {
            // Keep system typing/paste out; every undoable step registers via UndoManager.record.
            undoManager.groupsByEvent = false
            undoManager.disableUndoRegistration()
        }
        // Initialize the guide before any keyboard opens so toasts on any host track it immediately.
        window.keyboardLayoutGuide.usesBottomSafeArea = false
        let coordinator = SceneCoordinator(undoManager: window.undoManager)
        self.coordinator = coordinator
        #if targetEnvironment(macCatalyst)
        // Room for a sheet.
        windowScene.sizeRestrictions?.minimumSize = CGSize(width: 760, height: 720)
        // The sidebar and the page's own bar reach the top of the window.
        windowScene.titlebar?.titleVisibility = .hidden
        windowScene.titlebar?.toolbar = nil
        #endif
        window.addGestureRecognizer(LastTouch())
        window.rootViewController = coordinator.rootViewController
        self.window = window
        window.makeKeyAndVisible()
        coordinator.start()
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
