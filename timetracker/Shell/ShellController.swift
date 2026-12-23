import UIKit

/// Shows the tab shell or the split shell for the current width.
final class ShellController: UIViewController {
    private let context: SceneContext
    private var shell: RootLayoutPolicy.Shell?

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard view.bounds.width > 0 else { return }
        let next: RootLayoutPolicy.Shell = traitCollection.horizontalSizeClass == .compact
            ? .compact
            : RootLayoutPolicy.shell(forWidth: view.bounds.width)
        guard next != shell else { return }
        shell = next
        setContent(next == .compact ? TabShellController(context: context) : SplitShellController(context: context))
    }
}
