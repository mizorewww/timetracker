import UIKit

/// What surrounds the pages: tabs, or a sidebar beside them.
protocol PageShell: UIViewController {
    func show(_ destination: TimeTrackerStore.DesktopDestination)
}

/// Shows the pages in tabs or beside the sidebar, as the current width allows.
final class ShellController: UIViewController {
    private let context: SceneContext
    private lazy var pages = ShellPages(context: context)
    private var shell: (kind: RootLayoutPolicy.Shell, controller: PageShell)?
    /// Moves worked times on with a running timer and forecasts with every day;
    /// the pages that show them follow the store.
    private lazy var clock = PageClock { [store = context.store] in store.refreshRollupDomain() }

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var currentPage: UINavigationController { pages[context.store.desktopDestination] }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func updateProperties() {
        super.updateProperties()
        clock.refresh(isLive: context.store.activeSegments.isEmpty == false)
        // Read also before there is a shell: only what was read is followed.
        let destination = context.store.desktopDestination
        shell?.controller.show(destination)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard view.bounds.width > 0 else { return }
        let kind = RootLayoutPolicy.shell(forWidth: view.bounds.width, traits: traitCollection)
        guard kind != shell?.kind else { return }
        // Leaving the window takes the caret from a page being written.
        let writer = sequence(first: view.firstResponder as UIResponder?, next: { $0?.next })
            .lazy.compactMap { $0 as? PageEditorViewController }.first
        let resumeWriting = writer?.caretKeeper()
        // Before the next shell takes the pages: the old one would take them
        // out of the window again.
        removeContent()
        let next: PageShell = kind == .compact
            ? TabShellController(context: context, pages: pages)
            : SplitShellController(context: context, pages: pages)
        shell = (kind, next)
        // Before it is in the window: the tabs would open the first page.
        next.show(context.store.desktopDestination)
        setContent(next)
        guard let resumeWriting else { return }
        DispatchQueue.main.async { [weak self] in
            self?.view.layoutIfNeeded()
            resumeWriting()
        }
    }
}
