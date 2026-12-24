import UIKit

/// Sidebar plus the selected destination, for widths that hold both columns.
final class SplitShellController: UISplitViewController {
    private let context: SceneContext
    private var shown: TimeTrackerStore.DesktopDestination?
    /// Kept, so that a page is as it was left.
    private var pages: [TimeTrackerStore.DesktopDestination: UIViewController] = [:]

    init(context: SceneContext) {
        self.context = context
        super.init(style: .doubleColumn)
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        primaryBackgroundStyle = .sidebar
        minimumPrimaryColumnWidth = 220
        // Room for the name of a nested task.
        preferredPrimaryColumnWidth = 340
        maximumPrimaryColumnWidth = 400
        setViewController(PageFactory.sidebar(context: context), for: .primary)
        view.accessibilityIdentifier = "ipad.splitNavigation"
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func updateProperties() {
        super.updateProperties()
        let destination = context.store.desktopDestination
        guard destination != shown else { return }
        shown = destination
        let page = pages[destination] ?? PageFactory.page(for: destination, context: context, shell: .regular)
        pages[destination] = page
        setViewController(page, for: .secondary)
    }
}
