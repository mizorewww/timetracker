import SnapKit
import UIKit

/// One tab per destination, with the persistent timer bar in `bottomAccessory`.
final class TabShellController: UITabBarController, UITabBarControllerDelegate, PageShell {
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private lazy var timerBar = makeTimerBar()
    /// Neutral wrapper owned by `UITabAccessory` so hoisting `timerBar` above
    /// the keyboard never collides with `UITabBarController`'s accessory lifecycle.
    private let accessoryContainer = UIView()
    private var accessory: UITabAccessory?
    private var keyboardHost: UIVisualEffectView?
    private var isHoistedAboveKeyboard = false

    init(context: SceneContext, pages: ShellPages) {
        self.context = context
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

    override func viewDidLoad() {
        super.viewDidLoad()
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        timerBar.pin(to: accessoryContainer)
        setNeedsUpdateProperties()
    }

    override func updateProperties() {
        super.updateProperties()
        let shouldShow = timerBar.refresh()
        synchronizeAccessory(shouldShow: shouldShow)
    }

    /// What takes the place of the tabs, for choosing rows or for writing, takes that of the timer too.
    override func setTabBarHidden(_ hidden: Bool, animated: Bool) {
        super.setTabBarHidden(hidden, animated: animated)
        synchronizeAccessory(shouldShow: timerBar.refresh())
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

    // MARK: - Timer Bar Hosting

    private func makeTimerBar() -> TimerBarView {
        let bar = TimerBarView(context: context)
        bar.onWillBeginInlineEditing = { [weak self] in
            self?.hoistBarAboveKeyboard()
        }
        bar.onDidEndInlineEditing = { [weak self] in
            self?.returnBarToAccessory()
        }
        return bar
    }

    private func synchronizeAccessory(shouldShow: Bool) {
        guard isHoistedAboveKeyboard == false else { return }
        if shouldShow, isTabBarHidden == false {
            if timerBar.superview !== accessoryContainer {
                timerBar.removeFromSuperview()
                timerBar.pin(to: accessoryContainer)
            }
            if bottomAccessory == nil {
                let next = accessory ?? UITabAccessory(contentView: accessoryContainer)
                accessory = next
                setBottomAccessory(next, animated: view.window != nil)
            }
        } else if bottomAccessory != nil {
            setBottomAccessory(nil, animated: view.window != nil)
        }
    }

    /// Moves the same `TimerBarView` into a matching glass pill pinned above
    /// `keyboardLayoutGuide` while the user types a post-stop note, because
    /// `UITabBarController.bottomAccessory` sits beneath the software keyboard.
    private func hoistBarAboveKeyboard() {
        guard isHoistedAboveKeyboard == false else { return }
        isHoistedAboveKeyboard = true
        // The bar takes its place.
        UndoToast.dismiss(in: view.window)
        timerBar.removeFromSuperview()
        setBottomAccessory(nil, animated: false)

        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let host = UIVisualEffectView(effect: effect)
        host.cornerConfiguration = .capsule()
        timerBar.pin(to: host.contentView)
        let edge = UIScrollEdgeElementContainerInteraction()
        edge.scrollView = (selectedViewController as? UINavigationController)?.topViewController?.contentScrollView(for: .bottom)
        edge.edge = .bottom
        host.addInteraction(edge)

        view.addSubview(host)
        host.snp.makeConstraints { make in
            make.centerX.equalTo(view.safeAreaLayoutGuide)
            make.leading.greaterThanOrEqualTo(view.safeAreaLayoutGuide).inset(16)
            make.trailing.lessThanOrEqualTo(view.safeAreaLayoutGuide).inset(16)
            make.width.equalTo(520).priority(.high)
            make.bottom.lessThanOrEqualTo(view.keyboardLayoutGuide.snp.top).offset(-8)
            if tabBar.isHidden == false, tabBar.frame.midY > view.bounds.midY {
                make.bottom.lessThanOrEqualTo(tabBar.snp.top).offset(-8)
            }
            make.bottom.equalTo(view.keyboardLayoutGuide.snp.top).offset(-8).priority(.high)
        }
        keyboardHost = host
        view.layoutIfNeeded()
    }

    private func returnBarToAccessory() {
        guard isHoistedAboveKeyboard else { return }
        isHoistedAboveKeyboard = false
        timerBar.removeFromSuperview()
        keyboardHost?.removeFromSuperview()
        keyboardHost = nil
        timerBar.pin(to: accessoryContainer)
        synchronizeAccessory(shouldShow: timerBar.refresh())
        setNeedsUpdateProperties()
    }
}
