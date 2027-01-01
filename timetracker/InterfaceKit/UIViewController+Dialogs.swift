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

    /// Asks for a line of text. `unfinished` is what is kept of it while it is typed, and of nil once this is closed.
    func askText(
        title: String, message: String? = nil, text: String, placeholder: String,
        saveTitle: String = AppStrings.save, isRequired: Bool = false, clearTitle: String? = nil,
        unfinished: @escaping (String?) -> UnfinishedDrafts.Form?, onSave: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        func action(_ title: String, _ style: UIAlertAction.Style, _ perform: @escaping () -> Void = {}) -> UIAlertAction {
            UIAlertAction(title: title, style: style) { _ in
                UnfinishedDrafts.form = unfinished(nil)
                perform()
            }
        }
        let save = action(saveTitle, .default) { [weak alert] in onSave(alert?.textFields?.first?.text) }
        let check = { save.isEnabled = isRequired == false || UserText.singleLine($0 ?? "").isEmpty == false }
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
            field.returnKeyType = .done
            field.addAction(UIAction { [weak field] _ in
                check(field?.text)
                UnfinishedDrafts.form = unfinished(field?.text)
            }, for: .editingChanged)
        }
        check(text)
        alert.addAction(action(AppStrings.cancel, .cancel))
        if let clearTitle { alert.addAction(action(clearTitle, .destructive) { onSave(nil) }) }
        alert.addAction(save)
        alert.preferredAction = save
        topmostPresented.present(alert, animated: true)
    }
}
