import UIKit

/// One tab per destination; the selected tab follows `desktopDestination`.
final class TabShellController: UITabBarController, UITabBarControllerDelegate {
    private let context: SceneContext

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        tabBarMinimizeBehavior = .onScrollDown
        tabs = TimeTrackerStore.DesktopDestination.allCases.map { destination in
            UITab(
                title: destination.title,
                image: UIImage(systemName: destination.visual.symbolName),
                identifier: destination.rawValue
            ) { _ in
                PageFactory.page(for: destination, context: context, shell: .compact)
            }
        }
        // The tab bar reports its first tab as selected when it has a delegate
        // before it knows the store's destination.
        selectedTab = tab(forIdentifier: context.store.desktopDestination.rawValue)
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func updateProperties() {
        super.updateProperties()
        selectedTab = tab(forIdentifier: context.store.desktopDestination.rawValue)
    }

    func tabBarController(_: UITabBarController, didSelectTab tab: UITab, previousTab _: UITab?) {
        guard let destination = TimeTrackerStore.DesktopDestination(rawValue: tab.identifier) else { return }
        context.store.desktopDestination = destination
    }

    /// Re-tapping the selected tab returns its page to the root, then to the
    /// top, as a system tab bar does.
    func tabBarController(_: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        guard tab == selectedTab,
              let destination = TimeTrackerStore.DesktopDestination(rawValue: tab.identifier)
        else { return true }
        switch destination {
        case .today: context.store.todayTaskRoute = nil
        case .tasks: context.store.closeTaskDetailNavigation()
        case .inbox, .pomodoro, .analytics: break
        }
        guard let navigation = tab.viewController as? UINavigationController else { return false }
        if navigation.viewControllers.count > 1 {
            navigation.popToRootViewController(animated: true)
        } else if let scrollView = navigation.topViewController?.contentScrollView(for: .top) {
            scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: true)
        }
        return false
    }
}
