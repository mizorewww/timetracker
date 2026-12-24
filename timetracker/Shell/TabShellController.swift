import UIKit

/// One tab per destination; the selected tab follows `desktopDestination`.
final class TabShellController: UITabBarController, UITabBarControllerDelegate {
    private let context: SceneContext
    private var shownRequestCount: Int

    init(context: SceneContext) {
        self.context = context
        shownRequestCount = context.store.destinationRequestCount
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
        let tab = tab(forIdentifier: context.store.desktopDestination.rawValue)
        let requestCount = context.store.destinationRequestCount
        if requestCount != shownRequestCount, tab == selectedTab { PageFactory.returnToStart(of: tab?.viewController) }
        shownRequestCount = requestCount
        selectedTab = tab
    }

    func tabBarController(_: UITabBarController, didSelectTab tab: UITab, previousTab _: UITab?) {
        guard let destination = TimeTrackerStore.DesktopDestination(rawValue: tab.identifier) else { return }
        context.store.desktopDestination = destination
    }

    /// Choosing the selected tab again returns its page to the start by itself,
    /// but does not scroll that to the top.
    func tabBarController(_: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
        if tab == selectedTab, let navigation = tab.viewController as? UINavigationController,
           navigation.viewControllers.count == 1,
           let scrollView = navigation.topViewController?.contentScrollView(for: .top)
        {
            scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: true)
        }
        return true
    }
}
