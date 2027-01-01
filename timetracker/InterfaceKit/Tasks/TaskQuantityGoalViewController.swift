import UIKit

/// The form of a task's quantity goal: how many of what.
final class TaskQuantityGoalViewController: EditorViewController {
    private let taskID: UUID?
    private let initial: TaskQuantityGoalDraft?
    /// Recorded amounts keep the unit, and clearing the goal clears them too.
    private let hasProgress: Bool
    private let onSave: (TaskQuantityGoalDraft?) -> Void
    private var draft: TaskQuantityGoalDraft

    init(taskID: UUID?, initial: TaskQuantityGoalDraft?, hasProgress: Bool, onSave: @escaping (TaskQuantityGoalDraft?) -> Void) {
        self.taskID = taskID
        self.initial = initial
        self.hasProgress = hasProgress
        self.onSave = onSave
        draft = if case let .quantityGoal(unfinished, taskID)? = UnfinishedDrafts.form, taskID == self.taskID {
            unfinished
        } else {
            initial ?? TaskQuantityGoalDraft(targetAmount: 0, unitLabel: "")
        }
        super.init()
        title = AppStrings.localized("task.quantity.editor.section")
    }

    private var error: Error? {
        TaskProgressDraftPersistencePolicy.quantityValidationError(for: draft)
    }

    override var hasUnsavedChanges: Bool {
        draft != initial ?? TaskQuantityGoalDraft(targetAmount: 0, unitLabel: "")
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        .quantityGoal(draft, taskID: taskID)
    }

    override var canSave: Bool {
        hasUnsavedChanges && error == nil
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        if initial == nil, hasUnsavedChanges == false { beginEditing(row: "target") }
    }

    override func makeSections() -> [ListSection] {
        var rows: [ListRow] = [
            .numberField(
                id: "target",
                title: AppStrings.localized("task.quantity.editor.target"),
                value: draft.targetAmount,
                onChange: { [weak self] in
                    self?.draft.targetAmount = $0
                    self?.reload()
                }
            ),
            hasProgress
                ? .text(id: "unit", title: AppStrings.localized("task.quantity.editor.unit"), value: draft.unitLabel)
                : .textField(
                    id: "unit",
                    title: AppStrings.localized("task.quantity.editor.unit"),
                    text: draft.unitLabel,
                    placeholder: AppStrings.localized("task.quantity.editor.unit.placeholder"),
                    configure: { $0.textAlignment = .right },
                    onChange: { [weak self] in
                        self?.draft.unitLabel = $0
                        self?.reload()
                    }
                ),
        ]
        // What is not filled in yet is not wrong.
        if draft.targetAmount != 0, UserText.singleLine(draft.unitLabel).isEmpty == false, let error {
            rows.append(.message(id: "validation", text: error.localizedDescription))
        }
        var sections = [ListSection(
            id: "goal",
            footer: AppStrings.localized(
                hasProgress ? "task.quantity.editor.unitLockedFooter" : "task.quantity.editor.footer"
            ),
            rows: rows
        )]
        if initial != nil {
            sections.append(ListSection(id: "clear", rows: [.button(
                id: "clear", title: AppStrings.localized("task.attr.clear"), symbol: "xmark", isDestructive: true
            ) { [weak self] in self?.clear() }]))
        }
        return sections
    }

    override func save() {
        draft.unitLabel = UserText.singleLine(draft.unitLabel)
        close(with: draft)
    }

    private func clear() {
        guard hasProgress else { return close(with: nil) }
        confirm(
            title: AppStrings.localized("task.quantity.editor.remove.title"),
            message: AppStrings.localized("task.quantity.editor.remove.message"),
            actionTitle: AppStrings.localized("task.quantity.editor.remove.confirm")
        ) { [weak self] in self?.close(with: nil) }
    }

    private func close(with goal: TaskQuantityGoalDraft?) {
        dismiss(animated: true) { [onSave] in onSave(goal) }
    }
}
