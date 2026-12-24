import UIKit

extension UIViewController {
    /// Asks before a destructive action.
    func confirm(
        title: String,
        message: String? = nil,
        actionTitle: String,
        action: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: actionTitle, style: .destructive) { _ in action() })
        alert.addAction(UIAlertAction(title: AppStrings.cancel, style: .cancel))
        topmostPresented.present(alert, animated: true)
    }

    /// Closes an editor sheet, asking first when edits would be lost.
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
            action: action
        )
    }
}
