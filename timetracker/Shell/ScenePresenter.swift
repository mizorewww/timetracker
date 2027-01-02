import UIKit

/// A sheet the router can track: it reports when it leaves the screen, however
/// it was dismissed.
protocol RoutedSheet: UIViewController {
    var onDismissed: (() -> Void)? { get set }
    /// What was done since then was done in the sheet.
    var openedAt: Date { get }
}

/// The navigation controller every UIKit sheet is wrapped in.
final class SheetNavigationController: UINavigationController, RoutedSheet {
    var onDismissed: (() -> Void)?
    let openedAt = Date()
    /// Presents the sheets this one opens on top of itself.
    var nestedPresenter: ScenePresenter?

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { ToastView.dismiss(in: view.window, on: self) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { onDismissed?() }
    }

    #if targetEnvironment(macCatalyst)
    /// In dark mode a sheet has the color of the window behind it.
    override func viewDidLoad() {
        super.viewDidLoad()
        let radius: CGFloat = 20
        sheetPresentationController?.preferredCornerRadius = radius
        view.layer.cornerRadius = radius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 1
        updateBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (sheet: Self, _) in sheet.updateBorder() }
    }

    private func updateBorder() {
        view.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }
    #endif

    // MARK: - Escape

    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close))]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Whatever is open on top of the sheet goes first, and so does what was typed into its search.
        if action == #selector(close) {
            guard let search = topViewController?.presentedViewController as? UISearchController else {
                return presentedViewController == nil && topViewController?.presentedViewController == nil
            }
            let isTyped = search.searchBar.searchTextField.isFirstResponder && search.enteredText != ""
            return isTyped == false && search.presentedViewController == nil
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Escape goes back a page, and closes the first the way a swipe does, so unsaved edits are asked about.
    @objc private func close() {
        guard popViewController(animated: true) == nil, let presentationController else { return }
        let delegate = presentationController.delegate
        if delegate?.presentationControllerShouldDismiss?(presentationController) == false {
            delegate?.presentationControllerDidAttemptToDismiss?(presentationController)
        } else {
            presentingViewController?.dismiss(animated: true)
        }
    }
}

/// Turns a router's sheet and the scene's feedback into presented controllers.
final class ScenePresenter {
    private let context: SceneContext
    private weak var host: UIViewController?
    private let showsFeedback: Bool
    private var observation: Task<Void, Never>?
    private var shown: (id: UUID, controller: UIViewController)?
    private weak var alert: UIAlertController?
    private var isTransitioning = false

    /// Only the scene's root presenter shows feedback; it always presents over
    /// the topmost sheet, including one a nested presenter opened.
    init(context: SceneContext, host: UIViewController, showsFeedback: Bool) {
        self.context = context
        self.host = host
        self.showsFeedback = showsFeedback
    }

    deinit {
        observation?.cancel()
    }

    func start() {
        guard observation == nil else { return }
        let router = context.presentationRouter
        let feedback = context.feedbackRouter
        observation = Task { [weak self] in
            for await _ in Observations({ (router.sheet?.id, feedback.current?.id) }) {
                self?.synchronize()
            }
        }
    }

    func stop() {
        observation?.cancel()
        observation = nil
    }

    private func synchronize() {
        guard isTransitioning == false, let host else { return }
        let wanted = context.presentationRouter.sheet
        if let shown, shown.id != wanted?.id {
            self.shown = nil
            guard shown.controller.presentingViewController != nil else { return synchronize() }
            transition { shown.controller.presentingViewController?.dismiss(animated: true, completion: $0) }
        } else if let wanted, shown == nil {
            let sheet = SheetFactory.sheet(for: wanted, context: context, host: host)
            sheet.onDismissed = { [weak self] in self?.sheetDidDisappear(wanted.id) }
            shown = (wanted.id, sheet)
            // A popover or question a page opened stays below the sheet; UIKit
            // would refuse to present beside it.
            transition { host.topmostPresented.present(sheet, animated: true, completion: $0) }
        } else {
            presentFeedbackIfNeeded(from: host)
        }
    }

    private func transition(_ body: (@escaping () -> Void) -> Void) {
        isTransitioning = true
        body { [weak self] in
            self?.isTransitioning = false
            self?.synchronize()
        }
    }

    private func sheetDidDisappear(_ id: UUID) {
        if shown?.id == id { shown = nil }
        context.presentationRouter.dismiss(presentationID: id)
        // An alert over that sheet went with it; show it again if unanswered.
        synchronize()
    }

    private func presentFeedbackIfNeeded(from host: UIViewController) {
        guard showsFeedback, let feedback = context.feedbackRouter.current,
              alert?.presentingViewController == nil
        else { return }
        let alert = UIAlertController(title: feedback.title, message: feedback.message, preferredStyle: .alert)
        let close = { [weak self] in
            self?.alert = nil
            self?.context.feedbackRouter.dismiss(feedbackID: feedback.id)
        }
        if let confirmation = feedback.confirmation {
            alert.addAction(UIAlertAction(title: confirmation.title, style: feedback.isDestructive ? .destructive : .default) { _ in
                close()
                confirmation.action()
            })
        }
        let dismissal = feedback.confirmation == nil ? AppStrings.localized("common.ok") : AppStrings.cancel
        alert.addAction(UIAlertAction(title: dismissal, style: .cancel) { _ in close() })
        self.alert = alert
        host.topmostPresented.present(alert, animated: true)
    }
}
