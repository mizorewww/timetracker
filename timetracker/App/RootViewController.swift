import UIKit

/// The window's root: the shell, or the recovery page while the store cannot
/// be written.
final class RootViewController: UIViewController {
    private let context: SceneContext
    private var showsShell = false
    private var hadFirstResponderBeforeHistoryMove = false
    private var suppressNextRootHistoryCommand = false
    private var isPerformingRootHistoryCommand = false

    private var sceneUndoManager: UndoManager? {
        context.undoManager ?? viewIfLoaded?.window?.undoManager
    }

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(presentUndoNotice), name: .undoManagerDidApplyNamedStep, object: context.undoManager
        )
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(historyWillMove), name: name, object: context.undoManager
            )
        }
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(historyDidMove), name: name, object: context.undoManager
            )
        }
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

    /// UIKit runs undo on the first responder first; if that step clears the first
    /// responder, UIKit forwards the same keypress here. Track that exact transition
    /// so we suppress only the duplicate forwarded call, never subsequent presses.
    @objc private func historyWillMove() {
        hadFirstResponderBeforeHistoryMove = isPerformingRootHistoryCommand == false
            && viewIfLoaded?.window?.firstResponder != nil
    }

    @objc private func historyDidMove() {
        let lostFocus = hadFirstResponderBeforeHistoryMove && viewIfLoaded?.window?.firstResponder == nil
        hadFirstResponderBeforeHistoryMove = false
        guard lostFocus else { return }
        suppressNextRootHistoryCommand = true
        DispatchQueue.main.async { [weak self] in self?.suppressNextRootHistoryCommand = false }
    }

    @objc func undo(_: Any?) {
        if suppressNextRootHistoryCommand {
            suppressNextRootHistoryCommand = false
            return
        }
        guard showsShell, let undoManager = sceneUndoManager, undoManager.canUndo else { return }
        isPerformingRootHistoryCommand = true
        defer { isPerformingRootHistoryCommand = false }
        undoManager.undo()
    }

    @objc func redo(_: Any?) {
        if suppressNextRootHistoryCommand {
            suppressNextRootHistoryCommand = false
            return
        }
        guard showsShell, let undoManager = sceneUndoManager, undoManager.canRedo else { return }
        isPerformingRootHistoryCommand = true
        defer { isPerformingRootHistoryCommand = false }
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
