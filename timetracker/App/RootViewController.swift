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

    // MARK: - Menu commands

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(performAppCommand) { return shownSafety == .ready }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        guard let appCommand = AppCommand(command) else { return }
        command.attributes = appCommand.isEnabled(in: context) ? [] : .disabled
    }

    @objc func performAppCommand(_ sender: UICommand) {
        guard let command = AppCommand(sender), command.isEnabled(in: context) else { return }
        command.perform(in: context)
    }
}
