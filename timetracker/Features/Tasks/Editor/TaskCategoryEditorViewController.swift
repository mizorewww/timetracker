import UIKit

/// Creates, edits or deletes a task category.
final class TaskCategoryEditorViewController: EditorViewController {
    private let context: SceneContext
    private let initialDraft: TaskCategoryEditorDraft
    private var draft: TaskCategoryEditorDraft
    private var hasFocusedTitle = false

    init(context: SceneContext, draft: TaskCategoryEditorDraft, edited: TaskCategoryEditorDraft? = nil) {
        self.context = context
        initialDraft = draft
        self.draft = edited ?? draft
        super.init()
        title = AppStrings.localized(draft.baseline == nil ? "taskCategory.new" : "taskCategory.edit")
        navigationItem.largeTitleDisplayMode = .never
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        .category(draft, from: initialDraft)
    }

    override var canSave: Bool {
        hasUnsavedChanges && UserText.singleLine(draft.title).isEmpty == false
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard draft.baseline == nil, hasFocusedTitle == false, hasUnsavedChanges == false else { return }
        hasFocusedTitle = true
        beginEditing(row: "title")
    }

    override func makeSections() -> [ListSection] {
        var info = [ListRow.textField(
            id: "title",
            text: draft.title,
            placeholder: AppStrings.localized("taskCategory.name"),
            configure: { $0.isName = true },
            onChange: { [weak self] in
                self?.draft.title = $0
                self?.reload()
            }
        )]
        info.append(.symbolPicker(
            id: "symbol",
            symbolName: draft.iconName,
            colorHex: draft.colorHex
        ) { [weak self] in self?.openSymbolPicker() })

        var sections = [
            ListSection(id: "info", rows: info),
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
        let store = context.store
        guard let outcome = context.feedbackRouter.perform({ try store.saveTaskCategoryDraft(draft) }) else {
            return
        }
        if let categoryID = outcome, let saved = store.taskCategory(for: categoryID) {
            if draft.baseline == nil {
                context.recordCategoryCreation(categoryID: categoryID)
            } else {
                let expectedMutationID = saved.clientMutationID
                var revert = TaskCategoryEditorDraft(category: saved)
                revert.title = initialDraft.title
                revert.colorHex = initialDraft.colorHex
                revert.iconName = initialDraft.iconName
                revert.includesInForecast = initialDraft.includesInForecast
                let name = String(format: AppStrings.localized("undo.category.editedFormat"), saved.title)
                context.registerUndo(name: name) { store in
                    guard store.taskCategory(for: categoryID)?.clientMutationID == expectedMutationID else {
                        return false
                    }
                    _ = try store.saveTaskCategoryDraft(revert)
                    return true
                }
            }
        }
        dismiss(animated: true)
    }

    private func confirmDeletion() {
        guard let baseline = draft.baseline,
              let category = context.store.taskCategory(for: baseline.categoryID) else { return }
        let categoryTitle = category.title
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), categoryTitle),
            message: AppStrings.localized("taskCategory.delete.confirm.message"),
            actionTitle: AppStrings.localized("taskCategory.delete")
        ) { [weak self] in
            guard let self,
                  let change = context.feedbackRouter.perform({ try self.context.store.deleteTaskCategory(baseline: baseline) })
            else { return }
            let message = String(format: AppStrings.localized("tasks.undo.deletedFormat"), categoryTitle)
            let actionName = String(format: AppStrings.localized("undo.category.deletedFormat"), categoryTitle)
            context.registerUndo(name: actionName, message: message) {
                try $0.restoreDeletedTaskCategory(change)
            }
            dismiss(animated: true)
        }
    }
}
