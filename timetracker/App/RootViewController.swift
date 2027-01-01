import UIKit

/// The window's root: the shell, or the recovery page while the store cannot
/// be written.
final class RootViewController: UIViewController {
    private let context: SceneContext
    private var showsShell = false

    /// Where an undo or redo comes from: what was typed in the field with the caret,
    /// which the field keeps itself, and then the steps of the window.
    private var histories: [UndoManager] {
        guard showsShell else { return [] }
        return [viewIfLoaded?.window?.firstResponder?.undoManager, context.undoManager].compactMap(\.self)
    }

    /// Not the steps of the window while an alert is open: what changes behind it cannot be seen.
    private func history(_ can: (UndoManager) -> Bool) -> UndoManager? {
        let isAlertOpen = topmostPresented is UIAlertController
        return histories.first { can($0) && (isAlertOpen == false || $0 !== context.undoManager) }
    }

    /// What the next undo takes back.
    var undoTitle: String? { histories.first(where: \.canUndo)?.undoTitle }

    /// What a field still keeps itself would be undone before the step that comes after it.
    @objc private func endTyping() {
        guard let field = viewIfLoaded?.window?.firstResponder, let typed = field.undoManager,
              typed !== context.undoManager, typed.canUndo
        else { return }
        // `field` may be the editor inside a text field, which cannot give up the focus itself.
        if let save = (field as? FormTextView)?.onEndTyping { save() } else { viewIfLoaded?.window?.endEditing(true) }
    }

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(showToast), name: .undoManagerHasMessage, object: context.undoManager
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(endTyping), name: .undoManagerWillRecordStep, object: context.undoManager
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

    var currentPage: UIViewController? { (children.first as? ShellController)?.currentPage }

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
            command.title = history.undoTitle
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
        guard motion == .motionShake, UIAccessibility.isShakeToUndoEnabled else { return }
        let presenter = topmostPresented
        guard presenter is UIAlertController == false else { return }
        let undoing = history(\.canUndo), redoing = history(\.canRedo)
        guard let title = undoing?.undoTitle ?? redoing?.redoMenuItemTitle else { return }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        if let undoing {
            alert.addAction(UIAlertAction(title: AppStrings.localized("common.undo"), style: .default) { _ in undoing.undo() })
        }
        if let redoing {
            alert.addAction(UIAlertAction(title: redoing.redoMenuItemTitle, style: .default) { _ in redoing.redo() })
        }
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        presenter.present(alert, animated: true)
    }

    @objc func performAppCommand(_ sender: UICommand) {
        guard let command = AppCommand(sender), command.isEnabled(in: context) else { return }
        command.perform(in: context)
    }

    @objc private func showToast(_ notification: Notification) {
        guard let message = notification.userInfo?["message"] as? String else { return }
        // A sheet that did it may be about to close.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // One the router has let go of is still there for a moment. Those that a page opened itself stay.
            let isLeaving = context.presentationRouter.sheet == nil && (presentedViewController as? RoutedSheet)?.onDismissed != nil
            var host = isLeaving ? self : topmostPresented
            while host is UIAlertController || host.isBeingDismissed, let presenting = host.presentingViewController {
                host = presenting
            }
            let container = host === self ? currentPage ?? self : host
            let page = (container as? UINavigationController)?.topViewController ?? container
            ToastView.show(message, on: page, above: (page as? ListViewController)?.bottomBar ?? (page as? HomeViewController)?.bottomBar)
        }
    }
}
