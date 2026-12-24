import UIKit

/// Builds each destination's page.
enum PageFactory {
    static func page(
        for destination: TimeTrackerStore.DesktopDestination,
        context: SceneContext,
        shell: RootLayoutPolicy.Shell
    ) -> UIViewController {
        let root: UIViewController = switch destination {
        case .today: HomeViewController(context: context, shell: shell)
        case .inbox: InboxViewController(context: context)
        case .tasks: TasksViewController(context: context)
        case .pomodoro: PomodoroViewController(context: context)
        case .analytics: AnalyticsViewController(context: context)
        }
        return PageNavigationController(
            root: root, destination: destination, store: context.store, prefersLargeTitles: shell == .compact
        ) { task in
            TaskDetailViewController(context: context, task: task, returnDestination: destination, shell: shell)
        }
    }

    static func sidebar(context: SceneContext) -> UIViewController {
        let navigation = UINavigationController(rootViewController: SidebarViewController(context: context))
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }
}
