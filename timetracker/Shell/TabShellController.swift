import UIKit

/// One tab per destination.
final class TabShellController: UITabBarController, UITabBarControllerDelegate, PageShell {
    private let store: TimeTrackerStore

    init(store: TimeTrackerStore, pages: ShellPages) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        tabBarMinimizeBehavior = .onScrollDown
        tabs = TimeTrackerStore.DesktopDestination.allCases.map { destination in
            UITab(
                title: destination.title,
                image: destination.visual.image,
                identifier: destination.rawValue
            ) { _ in
                let page = pages[destination]
                page.navigationBar.prefersLargeTitles = true
                // Its item still leads to the bar of an earlier tab shell.
                page.tabBarItem = UITabBarItem()
                return page
            }
        }
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ destination: TimeTrackerStore.DesktopDestination) {
        selectedTab = tab(forIdentifier: destination.rawValue)
    }

    func tabBarController(_: UITabBarController, didSelectTab tab: UITab, previousTab _: UITab?) {
        guard let destination = TimeTrackerStore.DesktopDestination(rawValue: tab.identifier) else { return }
        store.desktopDestination = destination
    }

    /// Choosing the selected tab again returns its page to the start by itself,
    /// but does not scroll that to the top.
    func tabBarController(_: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tab == selectedTab, let navigation = tab.viewController as? UINavigationController,
           navigation.viewControllers.count == 1
        {
            if let home = navigation.topViewController as? HomeViewController {
                home.handleRetapTodayTab()
            } else if let scrollView = navigation.topViewController?.contentScrollView(for: .top) {
                (scrollView.delegate as? ListViewController)?.scrollToTop()
            }
        }
        return true
    }
}
