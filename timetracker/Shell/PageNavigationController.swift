import UIKit

/// The pages of one destination. The tasks opened there show above the page
/// they were opened from.
final class PageNavigationController: UINavigationController, UINavigationControllerDelegate {
    private let destination: TimeTrackerStore.DesktopDestination
    private let context: SceneContext
    private var store: TimeTrackerStore { context.store }
    private var details: [(taskID: UUID, page: UIViewController)] = []
    private var returnsToStart = 0
    private var isOnScreen = false

    init(root: UIViewController, destination: TimeTrackerStore.DesktopDestination, context: SceneContext) {
        self.destination = destination
        self.context = context
        super.init(nibName: nil, bundle: nil)
        viewControllers = [root]
        delegate = self
        for name in [
            Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
            .undoManagerDidForgetStep, UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification,
        ] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoHistoryDidChange), name: name, object: nil)
        }
    }

    // MARK: - Undo

    private var root: RootViewController? { viewIfLoaded?.window?.rootViewController as? RootViewController }

    /// Undo has the same place on every page, whatever else is in its bar.
    func navigationController(_: UINavigationController, willShow page: UIViewController, animated _: Bool) {
        if page.navigationItem.pinnedTrailingGroup == nil {
            let item = UIBarButtonItem(
                title: AppStrings.localized("common.undo"), image: UIImage(systemName: "arrow.uturn.backward"),
                primaryAction: UIAction { [weak self] _ in self?.root?.undo(nil) }
            )
            item.accessibilityIdentifier = "page.undo"
            page.navigationItem.pinnedTrailingGroup = item.creatingFixedGroup()
        }
        setNeedsUpdateProperties()
    }

    @objc private func undoHistoryDidChange() { setNeedsUpdateProperties() }

    /// Holding the button says what it takes back.
    private func updateUndoItem() {
        guard let item = topViewController?.navigationItem.pinnedTrailingGroup?.barButtonItems.first else { return }
        let title = root?.undoTitle
        item.isEnabled = title != nil
        item.accessibilityValue = title
        item.menu = title.map {
            UIMenu(children: [UIAction(title: $0, image: item.image) { [weak self] _ in self?.root?.undo(nil) }])
        }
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
        updateUndoItem()
        let goesToStart = store.returnsToStart[destination, default: 0] != returnsToStart
        returnsToStart = store.returnsToStart[destination, default: 0]
        let path = store.openTaskPaths[destination] ?? []
        let previous = details.map(\.taskID)
        guard goesToStart || path != previous else { return }

        let kept = goesToStart ? [] : zip(path, details).prefix { $0 == $1.taskID }.map(\.1)
        let opened = path.dropFirst(kept.count).compactMap(store.task(for:)).map {
            (taskID: $0.id, page: ProjectPageViewController(context: context, task: $0, returnDestination: destination))
        }
        var pages = goesToStart ? [viewControllers[0]] : viewControllers
        // What a closed detail had opened goes with it.
        if kept.count < details.count, let index = pages.firstIndex(of: details[kept.count].page) {
            pages.removeSubrange(index...)
        }
        pages += opened.map(\.page)
        details = kept + opened.map { ($0.taskID, $0.page) }
        guard pages != viewControllers else { return }
        // Moving to an unrelated detail swaps the pages in place.
        setViewControllers(pages, animated: isOnScreen && (path.starts(with: previous) || previous.starts(with: path)))
    }

    /// Runs once a pop has finished; a swipe back that was cancelled ends with
    /// the detail still in the stack.
    func navigationController(_: UINavigationController, didShow _: UIViewController, animated _: Bool) {
        let shown = details.prefix { viewControllers.contains($0.page) }
        guard shown.count < details.count else { return }
        details = Array(shown)
        store.openTaskPaths[destination] = shown.map(\.taskID)
    }
}
