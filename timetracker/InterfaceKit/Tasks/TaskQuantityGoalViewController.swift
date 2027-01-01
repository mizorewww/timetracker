import UIKit

/// The form of a task's quantity goal: how many of what.
final class TaskQuantityGoalViewController: EditorViewController {
    private let initial: TaskQuantityGoalDraft?
    /// Recorded amounts keep the unit, and clearing the goal clears them too.
    private let hasProgress: Bool
    private let unfinished: (TaskQuantityGoalDraft?) -> UnfinishedDrafts.Form?
    private let onSave: (TaskQuantityGoalDraft?) -> Void
    private var draft: TaskQuantityGoalDraft

    /// `unfinished` is what is kept of a changed goal, and of none once this is closed.
    init(
        initial: TaskQuantityGoalDraft?, edited: TaskQuantityGoalDraft? = nil, hasProgress: Bool,
        unfinished: @escaping (TaskQuantityGoalDraft?) -> UnfinishedDrafts.Form?, onSave: @escaping (TaskQuantityGoalDraft?) -> Void
    ) {
        self.initial = initial
        self.hasProgress = hasProgress
        self.unfinished = unfinished
        self.onSave = onSave
        draft = edited ?? initial ?? TaskQuantityGoalDraft(targetAmount: 0, unitLabel: "")
        super.init()
        title = AppStrings.localized("task.quantity.editor.section")
    }

    /// For a task whose page is not open.
    convenience init(context: SceneContext, taskID: UUID, edited: TaskQuantityGoalDraft) {
        let store = context.store, task = store.task(for: taskID)
        self.init(
            initial: task.flatMap { store.editorDraft(for: $0).quantityGoal }, edited: edited,
            hasProgress: task.map { TaskAttributeContext(draft: store.editorDraft(for: $0), store: store).hasQuantityProgress } ?? false,
            unfinished: { $0.map { .quantityGoal($0, taskID: taskID) } }
        ) { goal in
            guard var values = store.task(for: taskID).map({ store.attributeValues(of: $0) }) else { return }
            values.quantityGoal = goal
            _ = context.applyAttributes(values, toTaskID: taskID)
        }
        navigationItem.subtitle = task?.title
    }

    private var error: Error? {
        TaskProgressDraftPersistencePolicy.quantityValidationError(for: draft)
    }

    override var hasUnsavedChanges: Bool {
        draft != initial ?? TaskQuantityGoalDraft(targetAmount: 0, unitLabel: "")
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        unfinished(draft)
    }

    override var formBelow: UnfinishedDrafts.Form? {
        unfinished(nil)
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
