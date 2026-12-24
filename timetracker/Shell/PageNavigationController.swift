import UIKit

/// The pages of one destination. The task opened there shows above the page it
/// was opened from.
final class PageNavigationController: UINavigationController, UINavigationControllerDelegate {
    private let destination: TimeTrackerStore.DesktopDestination
    private let makeDetail: (TaskNode) -> UIViewController
    private let store: TimeTrackerStore
    private var detail: (taskID: UUID, page: UIViewController)?
    private var shownRequestCount: Int
    private var isOnScreen = false

    init(
        root: UIViewController,
        destination: TimeTrackerStore.DesktopDestination,
        store: TimeTrackerStore,
        prefersLargeTitles: Bool,
        makeDetail: @escaping (TaskNode) -> UIViewController
    ) {
        self.destination = destination
        self.store = store
        self.makeDetail = makeDetail
        shownRequestCount = store.destinationRequestCount
        super.init(nibName: nil, bundle: nil)
        viewControllers = [root]
        navigationBar.prefersLargeTitles = prefersLargeTitles
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isOnScreen = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isOnScreen = false
    }

    override func updateProperties() {
        super.updateProperties()
        let requestCount = store.destinationRequestCount
        // Asking for the open page again closes what it opened.
        let returnsToStart = requestCount != shownRequestCount && isOnScreen
            && store.desktopDestination == destination
        shownRequestCount = requestCount
        let taskID = store.openTaskIDs[destination]
        guard returnsToStart || taskID != detail?.taskID else { return }

        var pages = viewControllers
        if let index = pages.firstIndex(where: { $0 === detail?.page }) { pages.removeSubrange(index...) }
        if returnsToStart { pages = [pages[0]] }
        let previous = detail
        detail = taskID.flatMap(store.task(for:)).map { ($0.id, makeDetail($0)) }
        if let detail { pages.append(detail.page) }
        guard pages != viewControllers else { return }
        // Moving between two details swaps them in place.
        setViewControllers(pages, animated: isOnScreen && (previous == nil || detail == nil))
    }

    /// Runs once a pop has finished; a swipe back that was cancelled ends with
    /// the detail still in the stack.
    func navigationController(_: UINavigationController, didShow _: UIViewController, animated _: Bool) {
        guard let detail, viewControllers.contains(detail.page) == false else { return }
        self.detail = nil
        store.openTaskIDs[destination] = nil
    }
}
