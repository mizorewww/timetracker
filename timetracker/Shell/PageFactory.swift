import SwiftUI
import UIKit

/// Builds each destination's page. Pages still written in SwiftUI are hosted.
enum PageFactory {
    static func page(
        for destination: TimeTrackerStore.DesktopDestination,
        context: SceneContext,
        shell: RootLayoutPolicy.Shell
    ) -> UIViewController {
        let store = context.store
        return switch destination {
        case .today:
            taskNavigation(
                root: shell == .compact
                    ? host(HostedCompactToday(context: context), context: context, shell: shell)
                    : host(DesktopMainView(store: store), context: context, shell: shell),
                route: \.todayTaskRoute,
                destination: .today,
                context: context,
                shell: shell
            )
        case .inbox:
            host(NavigationStack { InboxView(store: store) }, context: context, shell: shell)
        case .tasks:
            taskNavigation(
                root: TasksViewController(context: context),
                route: \.tasksRoute,
                destination: .tasks,
                context: context,
                shell: shell
            )
        case .pomodoro:
            host(NavigationStack { PomodoroView(store: store) }, context: context, shell: shell)
        case .analytics:
            navigation(AnalyticsViewController(context: context), shell: shell)
        }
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
        TaskNavigationController(rootViewController: root, store: context.store, route: route) { taskID in
            taskDetail(taskID, route: route, returnDestination: destination, context: context, shell: shell)
        }
    }

    /// The task detail page, pushed for the task `route` names.
    private static func taskDetail(
        _ taskID: UUID,
        route: TaskNavigationController.Route,
        returnDestination: TimeTrackerStore.DesktopDestination,
        context: SceneContext,
        shell: RootLayoutPolicy.Shell
    ) -> UIViewController {
        let store = context.store
        return host(TaskDetailView(
            store: store,
            taskID: taskID,
            returnDestination: returnDestination,
            dismissDetail: {
                guard store[keyPath: route]?.taskID == taskID else { return }
                store[keyPath: route] = nil
            },
            replaceDetail: { store[keyPath: route] = store.prepareTaskDetailRoute($0) }
        ), context: context, shell: shell)
    }

    private static func navigation(_ root: UIViewController, shell: RootLayoutPolicy.Shell) -> UIViewController {
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = shell == .compact
        return navigation
    }

    private static func host(
        _ page: some View,
        context: SceneContext,
        shell: RootLayoutPolicy.Shell
    ) -> UIViewController {
        UIHostingController(rootView: page
            .environment(context.presentationRouter)
            .environment(context.feedbackRouter)
            .environment(\.layoutShell, shell))
    }
}

private struct HostedCompactToday: View {
    let context: SceneContext

    var body: some View {
        let store = context.store
        CompactHomeView(
            store: store,
            openSettings: { context.presentationRouter.present(.settings) },
            openTask: store.openTodayTaskDetail
        )
        .environment(\.pageLiveClocksActive, store.desktopDestination == .today)
    }
}
