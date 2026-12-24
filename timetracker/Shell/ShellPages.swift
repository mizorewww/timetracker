import UIKit

/// The sidebar and the page of each destination. They are built when first
/// shown and then stay, so that a page is as it was left, also after the window
/// changed its size and with it the shell around the page.
final class ShellPages {
    private(set) lazy var sidebar: UIViewController = {
        let navigation = UINavigationController(rootViewController: SidebarViewController(context: context))
        navigation.navigationBar.prefersLargeTitles = true
        return navigation
    }()

    private var pages: [TimeTrackerStore.DesktopDestination: PageNavigationController] = [:]
    private let context: SceneContext

    init(context: SceneContext) {
        self.context = context
    }

    subscript(destination: TimeTrackerStore.DesktopDestination) -> PageNavigationController {
        if let page = pages[destination] { return page }
        let root: UIViewController = switch destination {
        case .today: HomeViewController(context: context)
        case .inbox: InboxViewController(context: context)
        case .tasks: TasksViewController(context: context)
        case .pomodoro: PomodoroViewController(context: context)
        case .analytics: AnalyticsViewController(context: context)
        }
        let page = PageNavigationController(root: root, destination: destination, context: context)
        pages[destination] = page
        return page
    }
}
