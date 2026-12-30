import UIKit

/// The window's root: the shell, or the recovery page while the store cannot
/// be written.
final class RootViewController: UIViewController {
    private let context: SceneContext
    private var showsShell = false

    /// The history the next undo or redo comes from: what was typed in the field with
    /// the caret, which the field keeps itself, and then the steps of the window.
    private func history(_ can: (UndoManager) -> Bool) -> UndoManager? {
        guard showsShell else { return nil }
        let window = viewIfLoaded?.window
        return [window?.firstResponder?.undoManager, context.undoManager ?? window?.undoManager]
            .compactMap(\.self).first(where: can)
    }

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(presentUndoNotice), name: .undoManagerDidApplyNamedStep, object: context.undoManager
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
    }

    /// Called once the scene's store is configured.
    func showContent() {
        let safety = AppCloudSync.persistenceWriteSafety
        showsShell = safety == .ready
        setContent(showsShell
            ? ShellController(context: context)
            : PersistenceRecoveryViewController(safety: safety))
        // UI tests wait for this identifier before they touch the app.
        if showsShell { view.accessibilityIdentifier = "app.initialConfiguration.ready" }
    }

    // MARK: - Menu commands & window-wide undo

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(performAppCommand) { return showsShell }
        if action == #selector(undo(_:)) { return history(\.canUndo) != nil }
        if action == #selector(redo(_:)) { return history(\.canRedo) != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        if command.action == #selector(undo(_:)), let history = history(\.canUndo) {
            command.title = history.undoMenuItemTitle
            return
        }
        if command.action == #selector(redo(_:)), let history = history(\.canRedo) {
            command.title = history.redoMenuItemTitle
            return
        }
        guard let appCommand = AppCommand(command) else { return }
        command.title = appCommand.title(in: context)
        command.attributes = appCommand.isEnabled(in: context) ? [] : .disabled
    }

    /// UIKit gives Cmd+Z to the view with the caret alone, and does so before any key
    /// command. Taken on its way there, one press is one step in every field. Text an
    /// input method is still composing stays with UIKit.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let composing = (viewIfLoaded?.window?.firstResponder as? UITextInput)?.markedTextRange != nil
        guard composing == false,
              let key = presses.first?.key,
              key.charactersIgnoringModifiers.lowercased() == "z"
        else { return super.pressesBegan(presses, with: event) }
        switch key.modifierFlags.subtracting(.alphaShift) {
        case .command: undo(nil)
        case [.command, .shift]: redo(nil)
        default: super.pressesBegan(presses, with: event)
        }
    }

    @objc func undo(_: Any?) { history(\.canUndo)?.undo() }

    @objc func redo(_: Any?) { history(\.canRedo)?.redo() }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        // UIKit asks by itself when the view with the caret has something to undo.
        guard motion == .motionShake,
              viewIfLoaded?.window?.firstResponder?.undoManager?.canUndo != true,
              let history = history(\.canUndo)
        else {
            return
        }
        let presenter = topmostPresented
        guard presenter is UIAlertController == false else { return }
        let alert = UIAlertController(
            title: history.undoMenuItemTitle,
            message: nil,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: AppStrings.localized("common.undo"), style: .default) { [weak self] _ in
            self?.undo(nil)
        })
        presenter.present(alert, animated: true)
    }

    @objc func performAppCommand(_ sender: UICommand) {
        guard let command = AppCommand(sender), command.isEnabled(in: context) else { return }
        command.perform(in: context)
    }

    @objc private func presentUndoNotice(_ notification: Notification) {
        guard let message = notification.userInfo?["message"] as? String else { return }
        var host = topmostPresented
        while host is UIAlertController || host.isBeingDismissed,
              let presenting = host.presentingViewController
        {
            host = presenting
        }
        UndoToast.showNotice(in: host.visibleToastHost, message: message)
    }
}
