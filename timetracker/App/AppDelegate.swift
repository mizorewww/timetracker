import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // iCloud may launch the app without a scene, and imports into an open store.
        _ = AppModelContainerFactory.shared
        // Activated at launch so background transfers do not depend on a scene.
        WatchConnectivityBridge.shared.activateIfSupported()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(adoptSceneIfNeeded),
            name: UIScene.willConnectNotification,
            object: nil
        )
        return true
    }

    /// UIKit reconnects a saved session with the delegate class it was saved
    /// with and never asks for a configuration again. Sessions saved by the
    /// SwiftUI version of the app name SwiftUI's own delegate, which leaves this
    /// app without a window or crashes, so such a scene gets `SceneDelegate`.
    @objc private func adoptSceneIfNeeded(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene.session.role == .windowApplication,
              scene.delegate is SceneDelegate == false
        else { return }
        let delegate = SceneDelegate()
        scene.delegate = delegate
        delegate.connect(to: scene)
    }

    func application(
        _: UIApplication,
        configurationForConnecting session: UISceneSession,
        options _: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        AppCommand.buildMenu(with: builder)
    }
}
