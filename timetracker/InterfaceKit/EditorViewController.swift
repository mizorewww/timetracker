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

    /// Set to a prefix to identify the buttons as `<prefix>.cancel` and `.save`.
    var identifierPrefix: String? {
        nil
    }

    private lazy var saveItem = UIBarButtonItem(
        systemItem: .save,
        primaryAction: UIAction { [weak self] _ in self?.save() }
    )

    func save() {}

    override func viewDidLoad() {
        super.viewDidLoad()
        let cancelItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.cancel() }
        )
        if let identifierPrefix {
            cancelItem.accessibilityIdentifier = "\(identifierPrefix).cancel"
            saveItem.accessibilityIdentifier = "\(identifierPrefix).save"
        }
        navigationItem.leftBarButtonItem = cancelItem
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
    }

    // MARK: - Return

    /// Without priority, so a text view still gets its new line.
    override var keyCommands: [UIKeyCommand]? {
        (super.keyCommands ?? []) + [UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(saveWithReturn))]
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(saveWithReturn) {
            // A second Return while the sheet leaves must not save again.
            return canSave && presentedViewController == nil && navigationController?.isBeingDismissed != true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func saveWithReturn() {
        save()
    }

    // MARK: - Closing

    private func cancel() {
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
