import UIKit

/// Creates, edits or deletes a task category.
final class TaskCategoryEditorViewController: EditorViewController {
    private let context: SceneContext
    private let initialDraft: TaskCategoryEditorDraft
    private var draft: TaskCategoryEditorDraft
    private weak var titleField: UITextField?
    private var hasFocusedTitle = false

    init(context: SceneContext, draft: TaskCategoryEditorDraft) {
        self.context = context
        initialDraft = draft
        self.draft = draft
        super.init()
        title = AppStrings.localized(draft.baseline == nil ? "taskCategory.new" : "taskCategory.edit")
        navigationItem.largeTitleDisplayMode = .never
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var canSave: Bool {
        UserText.singleLine(draft.title).isEmpty == false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard draft.baseline == nil, hasFocusedTitle == false else { return }
        hasFocusedTitle = true
        titleField?.becomeFirstResponder()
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

    private func openSymbolPicker() {
        view.endEditing(true)
        show(SymbolPickerViewController(symbolName: draft.iconName, colorHex: draft.colorHex) {
            [weak self] symbolName, colorHex in
            self?.draft.iconName = symbolName
            self?.draft.colorHex = colorHex
            self?.reload()
        }, sender: self)
    }

    override func save() {
        view.endEditing(true)
        if context.feedbackRouter.perform({ try context.store.saveTaskCategoryDraft(draft) }) != nil {
            dismiss(animated: true)
        }
    }

    private func confirmDeletion() {
        guard let baseline = draft.baseline,
              let category = context.store.taskCategory(for: baseline.categoryID) else { return }
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), category.title),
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
