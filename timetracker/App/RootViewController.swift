import UIKit

/// The window's root: the shell, or the recovery page while the store cannot
/// be written.
final class RootViewController: UIViewController {
    private let context: SceneContext
    private var showsShell = false
    private var historyJustMoved = false

    private var sceneUndoManager: UndoManager? {
        context.undoManager ?? viewIfLoaded?.window?.undoManager
    }

    init(context: SceneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(presentUndoNotice), name: .undoManagerDidApplyNamedStep, object: context.undoManager
        )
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
            undoManager.pruneStaleTimerActions(using: context.store)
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
            undoManager.pruneStaleTimerActions(using: context.store)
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

    /// UIKit undoes for the focused text itself. When that step takes the focus away,
    /// it hands the same key press on to here, which would take back a second step.
    @objc private func historyDidMove() {
        historyJustMoved = true
        DispatchQueue.main.async { [weak self] in self?.historyJustMoved = false }
    }

    @objc func undo(_: Any?) {
        guard showsShell, historyJustMoved == false, let undoManager = sceneUndoManager else { return }
        undoManager.pruneStaleTimerActions(using: context.store)
        guard undoManager.canUndo else { return }
        undoManager.undo()
    }

    @objc func redo(_: Any?) {
        guard showsShell, historyJustMoved == false, let undoManager = sceneUndoManager, undoManager.canRedo else { return }
        undoManager.redo()
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        // With an active first responder, UIKit presents its own shake-to-undo alert.
        guard motion == .motionShake,
              showsShell,
              let window = viewIfLoaded?.window,
              window.firstResponder == nil,
              let undoManager = sceneUndoManager
        else {
            return
        }
        undoManager.pruneStaleTimerActions(using: context.store)
        guard undoManager.canUndo else { return }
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
        guard let name = notification.userInfo?["name"] as? String else { return }
        let key = notification.userInfo?["isRedo"] as? Bool == true ? "undo.notice.redoneFormat" : "undo.notice.undoneFormat"
        let message = String(format: AppStrings.localized(key), name)
        UndoToast.showNotice(in: visibleToastHost, message: message)
    }

    /// Drills through presented sheets and container controllers to the active visible page
    /// so notices respect that page's safe area and bottom bar.
    private var visibleToastHost: UIViewController {
        var current = topmostPresented
        if current is UIAlertController, let presenting = current.presentingViewController {
            current = presenting
        }
        while true {
            if let split = current as? UISplitViewController,
               let secondary = split.viewController(for: .secondary)
            {
                current = secondary
            } else if let tab = current as? UITabBarController,
                      let selected = tab.selectedViewController
            {
                current = selected
            } else if let nav = current as? UINavigationController,
                      let top = nav.topViewController
            {
                current = top
            } else if let shell = current as? ShellController,
                      let child = shell.children.first
            {
                current = child
            } else if let root = current as? RootViewController,
                      let child = root.children.first
            {
                current = child
            } else if let home = current as? HomeViewController,
                      let active = home.activeToastHost
            {
                current = active
            } else {
                break
            }
        }
        return current
    }
}
