import UIKit

/// The window's root: the shell, or the recovery page while the store cannot
/// be written.
final class RootViewController: UIViewController {
    private let context: SceneContext
    private var showsShell = false

    private var sceneUndoManager: UndoManager? {
        context.undoManager ?? viewIfLoaded?.window?.undoManager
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
        if action == #selector(undo(_:)) {
            guard showsShell, let undoManager = sceneUndoManager else { return false }
            return undoManager.canUndo
        }
        if action == #selector(redo(_:)) {
            guard showsShell, let undoManager = sceneUndoManager else { return false }
            return undoManager.canRedo
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        if command.action == #selector(undo(_:)), let undoManager = sceneUndoManager {
            command.title = undoManager.undoMenuItemTitle
            return
        }
        if command.action == #selector(redo(_:)), let undoManager = sceneUndoManager {
            command.title = undoManager.redoMenuItemTitle
            return
        }
        guard let appCommand = AppCommand(command) else { return }
        command.title = appCommand.title(in: context)
        command.attributes = appCommand.isEnabled(in: context) ? [] : .disabled
    }

    /// A text view would undo on its own, and UIKit then passes the same press on here
    /// if that took the caret away. Taken first, one press is one step.
    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoWithKeys)),
            UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoWithKeys)),
        ]
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + commands
    }

    /// What was typed in the field with the caret goes before the window's steps.
    @objc private func undoWithKeys() {
        if let typing = viewIfLoaded?.window?.firstResponder?.undoManager, typing.canUndo { typing.undo() } else { undo(nil) }
    }

    @objc private func redoWithKeys() {
        if let typing = viewIfLoaded?.window?.firstResponder?.undoManager, typing.canRedo { typing.redo() } else { redo(nil) }
    }

    @objc func undo(_: Any?) {
        guard showsShell, let undoManager = sceneUndoManager, undoManager.canUndo else { return }
        undoManager.undo()
    }

    @objc func redo(_: Any?) {
        guard showsShell, let undoManager = sceneUndoManager, undoManager.canRedo else { return }
        undoManager.redo()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        // With an active first responder, UIKit presents its own shake-to-undo alert.
        guard motion == .motionShake,
              showsShell,
              let window = viewIfLoaded?.window,
              window.firstResponder == nil,
              let undoManager = sceneUndoManager,
              undoManager.canUndo
        else {
            return
        }
        let presenter = topmostPresented
        guard presenter is UIAlertController == false else { return }
        let alert = UIAlertController(
            title: undoManager.undoMenuItemTitle,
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
