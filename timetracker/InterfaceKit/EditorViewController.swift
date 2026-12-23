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
        navigationController?.isModalInPresentation = hasUnsavedChanges
    }

    private func cancel() {
        dismissEditor(hasUnsavedChanges: hasUnsavedChanges)
    }

    func presentationControllerDidAttemptToDismiss(_: UIPresentationController) {
        cancel()
    }
}
