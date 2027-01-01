import UIKit

/// A form in a sheet with Cancel and Save, which asks before edits are lost
/// however the sheet is closed.
class EditorViewController: ListViewController, UIAdaptivePresentationControllerDelegate {
    var hasUnsavedChanges: Bool {
        false
    }

    var canSave: Bool {
        true
    }

    private lazy var saveItem = UIBarButtonItem(
        systemItem: .save,
        primaryAction: UIAction { [weak self] _ in
            guard let self, isLeaving == false else { return }
            save()
        }
    )

    func save() {}

    /// A second tap or Return while the sheet leaves must not save again.
    private var isLeaving: Bool {
        navigationController?.isBeingDismissed == true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.cancel() }
        )
        navigationItem.rightBarButtonItem = saveItem
        // Save stays in reach while a long form scrolls.
        if #available(iOS 27, *) { navigationItem.navigationBarMinimization.minimizationBehavior = .never }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.presentationController?.delegate = self
    }

    override func updateProperties() {
        super.updateProperties()
        saveItem.isEnabled = canSave
        let form = hasUnsavedChanges && isLeaving == false ? unfinishedForm : nil
        guard form != nil || isKept else { return }
        isKept = form != nil
        UnfinishedDrafts.form = form ?? formBelow
    }

    /// The form as it stands, for when the app is ended before it is saved or thrown away.
    var unfinishedForm: UnfinishedDrafts.Form? {
        nil
    }

    /// The one this stands on, which goes on without it.
    var formBelow: UnfinishedDrafts.Form? {
        nil
    }

    private var isKept = false

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isLeaving, isKept else { return }
        isKept = false
        UnfinishedDrafts.form = formBelow
    }

    // MARK: - Return

    /// Without priority, so a text view still gets its new line.
    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(saveWithReturn))]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(saveWithReturn) {
            return canSave && presentedViewController == nil && isLeaving == false
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func saveWithReturn() {
        save()
    }

    // MARK: - Closing

    private func cancel() {
        // A name that was deleted altogether comes back as the typing ends, and is no change then.
        view.endEditing(true)
        dismissEditor(hasUnsavedChanges: hasUnsavedChanges)
    }

    /// Asked when it happens, so a choice made in a picker on top counts too.
    func presentationControllerShouldDismiss(_: UIPresentationController) -> Bool {
        hasUnsavedChanges == false
    }

    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        cancel()
    }
}
