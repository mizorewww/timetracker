import CoreData
import GameController
import UIKit
import UserNotifications

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // iCloud may launch the app without a scene, and imports into an open store.
        _ = AppModelContainerFactory.shared
        publishImportsWithoutScene()
        // The first time it is asked for, a keyboard is not known yet.
        _ = GCKeyboard.coalesced
        // Activated at launch so background transfers do not depend on a scene.
        WatchConnectivityBridge.shared.activateIfSupported()
        UNUserNotificationCenter.current().delegate = self
        #if targetEnvironment(macCatalyst)
        CommandLineAccess.update()
        #endif
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(adoptSceneIfNeeded),
            name: UIScene.willConnectNotification,
            object: nil
        )
        return true
    }

    /// A scene republishes what iCloud imports. While there is none, a timer
    /// stopped on another device would run on in the Live Activity and widget.
    private func publishImportsWithoutScene() {
        NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main
        ) { notification in
            let key = NSPersistentCloudKitContainer.eventNotificationUserInfoKey
            guard let event = notification.userInfo?[key] as? NSPersistentCloudKitContainer.Event,
                  event.type == .import, event.endDate != nil, event.succeeded
            else { return }
            MainActor.assumeIsolated {
                guard UIApplication.shared.connectedScenes.isEmpty else { return }
                SystemActionEffects.apply(
                    events: [.fullSync]
                )
            }
        }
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

// MARK: - The end of a focus or break

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _: UNUserNotificationCenter, willPresent _: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let rawURL = response.notification.request.content.userInfo[TaskReminderNotification.deepLinkURLUserInfoKey]
            as? String
        guard let url = URL(string: rawURL ?? "timetracker://open/pomodoro") else { return }
        await UIApplication.shared.open(url)
    }
}
