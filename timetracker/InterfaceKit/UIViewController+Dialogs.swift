import UIKit

extension UIViewController {
    /// Asks before a destructive action.
    func confirm(
        title: String,
        message: String? = nil,
        actionTitle: String,
        actionIdentifier: String? = nil,
        cancelIdentifier: String? = nil,
        action: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        let confirm = UIAlertAction(title: actionTitle, style: .destructive) { _ in action() }
        confirm.accessibilityIdentifier = actionIdentifier
        let cancel = UIAlertAction(title: AppStrings.cancel, style: .cancel)
        cancel.accessibilityIdentifier = cancelIdentifier
        alert.addAction(confirm)
        alert.addAction(cancel)
        topmostPresented.present(alert, animated: true)
    }

    /// Closes an editor sheet, asking first when edits would be lost. Keep
    /// `navigationController?.isModalInPresentation` equal to
    /// `hasUnsavedChanges` so a swipe cannot skip the question.
    func dismissEditor(hasUnsavedChanges: Bool) {
        guard hasUnsavedChanges else {
            dismiss(animated: true)
            return
        }
        confirmDiscard { [weak self] in self?.dismiss(animated: true) }
    }

    /// Asks before unsaved edits are thrown away.
    func confirmDiscard(action: @escaping () -> Void) {
        confirm(
            title: AppStrings.localized("editor.discard.title"),
            message: AppStrings.localized("editor.discard.message"),
            actionTitle: AppStrings.localized("editor.discard.confirm"),
            actionIdentifier: "editor.discard.confirm",
            cancelIdentifier: "editor.discard.cancel",
            action: action
        )
    }
}
