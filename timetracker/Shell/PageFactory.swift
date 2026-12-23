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
            if shell == .compact {
                host(HostedCompactToday(context: context), context: context, shell: shell)
            } else {
                host(NavigationStack { DesktopMainView(store: store) }, context: context, shell: shell)
            }
        case .inbox:
            host(NavigationStack { InboxView(store: store) }, context: context, shell: shell)
        case .tasks:
            host(TasksNavigationView(store: store), context: context, shell: shell)
        case .pomodoro:
            host(NavigationStack { PomodoroView(store: store) }, context: context, shell: shell)
        case .analytics:
            navigation(AnalyticsViewController(context: context), shell: shell)
        }
    }

    static func sidebar(context: SceneContext) -> UIViewController {
        host(SidebarView(store: context.store), context: context, shell: .regular)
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
        NavigationStack {
            CompactHomeView(
                store: store,
                openSettings: { context.presentationRouter.present(.settings) },
                openTask: store.openTodayTaskDetail
            )
            .todayTaskNavigationDestination(
                store: store,
                route: Binding(get: { store.todayTaskRoute }, set: { store.todayTaskRoute = $0 })
            )
        }
        .environment(\.pageLiveClocksActive, store.desktopDestination == .today)
    }
}
