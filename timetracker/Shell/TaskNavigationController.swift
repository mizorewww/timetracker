import UIKit

/// A page's navigation stack that opens the task detail its store route names
/// and clears the route when the user goes back.
final class TaskNavigationController: UINavigationController, UINavigationControllerDelegate {
    typealias Route = ReferenceWritableKeyPath<TimeTrackerStore, TasksRoute?>

    private let store: TimeTrackerStore
    private let route: Route
    private let makeDetail: (UUID) -> UIViewController?
    private var shown: (taskID: UUID, controller: UIViewController)?
    private var isOnScreen = false

    init(
        rootViewController: UIViewController,
        store: TimeTrackerStore,
        route: Route,
        prefersLargeTitles: Bool,
        makeDetail: @escaping (UUID) -> UIViewController?
    ) {
        self.store = store
        self.route = route
        self.makeDetail = makeDetail
        super.init(nibName: nil, bundle: nil)
        viewControllers = [rootViewController]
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
        if let taskID = store[keyPath: route]?.taskID, store.isTaskDetailRouteValid(taskID) == false {
            store[keyPath: route] = nil
        }
        let taskID = store[keyPath: route]?.taskID
        guard taskID != shown?.taskID else { return }
        let wasShowingDetail = shown != nil
        shown = taskID.flatMap { id in makeDetail(id).map { (id, $0) } }
        // Moving between two details swaps them in place.
        let animated = isOnScreen && (wasShowingDetail && shown != nil) == false
        setViewControllers([viewControllers[0]] + [shown?.controller].compactMap(\.self), animated: animated)
    }

    /// Runs once a pop has finished; a swipe back that was cancelled ends with
    /// the detail still in the stack.
    func navigationController(_: UINavigationController, didShow _: UIViewController, animated _: Bool) {
        guard let shown, viewControllers.contains(shown.controller) == false else { return }
        self.shown = nil
        store[keyPath: route] = nil
    }
}
