import UIKit

/// Builds each destination's page.
enum PageFactory {
    static func page(
        for destination: TimeTrackerStore.DesktopDestination,
        context: SceneContext,
        shell: RootLayoutPolicy.Shell
    ) -> UIViewController {
        switch destination {
        case .today:
            taskNavigation(
                root: HomeViewController(context: context, shell: shell),
                route: \.todayTaskRoute,
                destination: .today,
                context: context,
                shell: shell
            )
        case .inbox:
            navigation(InboxViewController(context: context), shell: shell)
        case .tasks:
            taskNavigation(
                root: TasksViewController(context: context),
                route: \.tasksRoute,
                destination: .tasks,
                context: context,
                shell: shell
            )
        case .pomodoro:
            navigation(PomodoroViewController(context: context), shell: shell)
        case .analytics:
            navigation(AnalyticsViewController(context: context), shell: shell)
        }
    }

    /// Asking for the open page again closes what it opened. A page with a
    /// route follows that.
    static func returnToStart(of page: UIViewController?) {
        guard page is TaskNavigationController == false else { return }
        (page as? UINavigationController)?.popToRootViewController(animated: true)
    }

    static func sidebar(context: SceneContext) -> UIViewController {
        let navigation = UINavigationController(rootViewController: SidebarViewController(context: context))
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }

    private static func taskNavigation(
        root: UIViewController,
        route: TaskNavigationController.Route,
        destination: TimeTrackerStore.DesktopDestination,
        context: SceneContext,
        shell: RootLayoutPolicy.Shell
    ) -> UIViewController {
        TaskNavigationController(
            rootViewController: root, store: context.store, route: route, prefersLargeTitles: shell == .compact
        ) { taskID in
            context.store.task(for: taskID).map {
                TaskDetailViewController(context: context, task: $0, returnDestination: destination, shell: shell)
            }
        }
    }

    private static func navigation(_ root: UIViewController, shell: RootLayoutPolicy.Shell) -> UIViewController {
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = shell == .compact
        return navigation
    }
}
