import UIKit

/// Sidebar plus the selected destination, for widths that hold both columns.
final class SplitShellController: UISplitViewController, PageShell {
    private let pages: ShellPages

    init(pages: ShellPages) {
        self.pages = pages
        super.init(style: .doubleColumn)
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
        primaryBackgroundStyle = .sidebar
        minimumPrimaryColumnWidth = 220
        // Room for the name of a nested task.
        preferredPrimaryColumnWidth = 340
        maximumPrimaryColumnWidth = 400
        // Else it would merge both columns into one before `ShellController`
        // replaces it by the tabs.
        traitOverrides.horizontalSizeClass = .regular
        setViewController(pages.sidebar, for: .primary)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show(_ destination: TimeTrackerStore.DesktopDestination) {
        let page = pages[destination]
        guard page != viewController(for: .secondary) else { return }
        page.navigationBar.prefersLargeTitles = false
        setViewController(page, for: .secondary)
    }
}
