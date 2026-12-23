import UIKit

/// Creates, edits or deletes a task category.
final class TaskCategoryEditorViewController: ListViewController {
    private let context: SceneContext
    private let initialDraft: TaskCategoryEditorDraft
    private var draft: TaskCategoryEditorDraft
    private weak var titleField: UITextField?
    private var hasFocusedTitle = false
    private lazy var saveButton = UIBarButtonItem(
        systemItem: .save,
        primaryAction: UIAction { [weak self] _ in self?.save() }
    )

    init(context: SceneContext, draft: TaskCategoryEditorDraft) {
        self.context = context
        initialDraft = draft
        self.draft = draft
        super.init()
        title = AppStrings.localized(draft.categoryID == nil ? "taskCategory.new" : "taskCategory.edit")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                dismissEditor(hasUnsavedChanges: self.draft != initialDraft)
            }
        )
        navigationItem.rightBarButtonItem = saveButton
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard draft.categoryID == nil, hasFocusedTitle == false else { return }
        hasFocusedTitle = true
        titleField?.becomeFirstResponder()
    }

    override func updateProperties() {
        super.updateProperties()
        navigationController?.isModalInPresentation = draft != initialDraft
        let isBlank = draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        saveButton.isEnabled = isBlank == false && validationMessage == nil
    }

    override func makeSections() -> [ListSection] {
        var info = [ListRow.textField(
            id: "title",
            text: draft.title,
            placeholder: AppStrings.localized("taskCategory.name"),
            configure: { [weak self] in self?.titleField = $0 },
            onChange: { [weak self] in
                self?.draft.title = $0
                self?.reload()
            }
        )]
        if let validationMessage {
            info.append(.text(
                id: "validation",
                title: validationMessage,
                symbol: "exclamationmark.triangle.fill",
                titleColor: .systemRed,
                identifier: "taskCategory.validation"
            ))
        }
        info.append(.symbolPicker(
            id: "symbol",
            symbolName: draft.iconName,
            colorHex: draft.colorHex,
            identifier: "symbol.picker.open.category"
        ) { [weak self] in self?.openSymbolPicker() })

        var sections = [
            ListSection(id: "info", header: AppStrings.localized("taskCategory.editor.info"), rows: info),
            ListSection(
                id: "forecast",
                footer: AppStrings.localized("taskCategory.includesForecast.footer"),
                rows: [.toggle(
                    id: "forecast",
                    title: AppStrings.localized("taskCategory.includesForecast"),
                    isOn: draft.includesInForecast
                ) { [weak self] in
                    self?.draft.includesInForecast = $0
                    self?.reload()
                }]
            ),
        ]
        if draft.baseline != nil {
            sections.append(ListSection(id: "delete", rows: [.button(
                id: "delete",
                title: AppStrings.localized("taskCategory.delete"),
                symbol: "trash",
                isDestructive: true
            ) { [weak self] in self?.confirmDeletion() }]))
        }
        return sections
    }

    private var validationMessage: String? {
        guard draft.title.isEmpty == false else { return nil }
        do {
            _ = try TaskPersistencePolicy.prepareCategory(
                title: draft.title,
                colorHex: draft.colorHex,
                iconName: draft.iconName
            )
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func openSymbolPicker() {
        view.endEditing(true)
        show(SymbolPickerViewController(symbolName: draft.iconName, colorHex: draft.colorHex) {
            [weak self] symbolName, colorHex in
            self?.draft.iconName = symbolName
            self?.draft.colorHex = colorHex
            self?.reload()
        }, sender: self)
    }

    private func save() {
        view.endEditing(true)
        if context.feedbackRouter.perform({ try context.store.saveTaskCategoryDraft(draft) }) != nil {
            dismiss(animated: true)
        }
    }

    private func confirmDeletion() {
        guard let baseline = draft.baseline else { return }
        confirm(
            title: AppStrings.localized("taskCategory.delete.confirm.title"),
            message: AppStrings.localized("taskCategory.delete.confirm.message"),
            actionTitle: AppStrings.localized("taskCategory.delete")
        ) { [weak self] in
            guard let self else { return }
            if context.feedbackRouter.perform({ try self.context.store.deleteTaskCategory(baseline: baseline) }) != nil {
                dismiss(animated: true)
            }
        }
    }
}
