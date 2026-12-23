import UIKit

/// The window's root: the shell, or the recovery page while the store cannot
/// be written.
final class RootViewController: UIViewController {
    private let context: SceneContext
    private var shownSafety: PersistenceWriteSafety?

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setReady(false)
    }

    /// UI tests wait for this identifier before they touch the app.
    func setReady(_ isReady: Bool) {
        view.accessibilityIdentifier = isReady
            ? "app.initialConfiguration.ready"
            : "app.initialConfiguration.pending"
    }

    override func updateProperties() {
        super.updateProperties()
        let safety = context.store.effectivePersistenceWriteSafety
        guard safety != shownSafety else { return }
        shownSafety = safety
        setContent(safety == .ready
            ? ShellController(context: context)
            : PersistenceRecoveryViewController(safety: safety))
    }
}
