import UIKit

/// The sheet that records progress towards a task's quantity goal, or changes
/// or deletes an earlier record.
final class TaskQuantityEntryViewController: EditorViewController {
    struct Draft: Codable, Equatable {
        var amount: Int
        var recordedAt: Date
    }

    private let context: SceneContext
    private let progress: TaskQuantityProgressSnapshot
    /// Nil when adding one.
    private let entry: TaskQuantityEntrySnapshot?
    private let initialDraft: Draft
    private var draft: Draft

    init(context: SceneContext, progress: TaskQuantityProgressSnapshot, entry: TaskQuantityEntrySnapshot?, edited: Draft? = nil) {
        self.context = context
        self.progress = progress
        self.entry = entry
        initialDraft = Draft(
            amount: entry?.amount ?? 0,
            recordedAt: entry?.recordedAt ?? context.store.recordDate(
                forTaskID: progress.taskID, on: context.presentationRouter.pageDay(in: context.store), at: Date()
            )
        )
        draft = edited ?? initialDraft
        super.init()
        title = AppStrings.localized(
            entry == nil ? "task.quantity.entry.editor.addTitle" : "task.quantity.entry.editor.editTitle"
        )
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        .quantityEntry(draft, progress: progress, entry: entry)
    }

    override var canSave: Bool {
        hasUnsavedChanges && isValid
    }

    private var isValid: Bool {
        TaskQuantityPolicy.valueRange.contains(draft.amount)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        if entry == nil, hasUnsavedChanges == false { beginEditing(row: "amount") }
    }

    override func makeSections() -> [ListSection] {
        var rows: [ListRow] = [
            .numberField(
                id: "amount",
                title: AppStrings.localized("task.quantity.entry.editor.amount"),
                value: draft.amount,
                onChange: { [weak self] in
                    self?.draft.amount = $0
                    self?.reload()
                }
            ),
        ]
        if hasUnsavedChanges, isValid == false {
            rows.append(.message(
                id: "validation",
                text: TaskQuantityEntryMutationError.invalidAmount.localizedDescription
            ))
        }
        rows += [
            .text(
                id: "unit",
                title: AppStrings.localized("task.quantity.entry.editor.unit"),
                value: progress.unitLabel
            ),
            .date(
                id: "date",
                title: AppStrings.localized("task.quantity.entry.editor.date"),
                date: draft.recordedAt,
                // One that was in the future already keeps its time.
                range: (nil, max(Date(), initialDraft.recordedAt))
            ) { [weak self] in
                self?.draft.recordedAt = $0
                self?.reload()
            },
        ]
        var sections = [ListSection(
            id: "entry",
            header: [
                context.store.task(for: progress.taskID)?.title,
                String(
                    format: AppStrings.localized("task.quantity.detail.progressFormat"),
                    progress.totalAmount, progress.targetAmount, progress.unitLabel
                ),
            ].compactMap(\.self).joined(separator: " · "),
            rows: rows
        )]
        if let entry {
            sections.append(ListSection(id: "delete", rows: [.button(
                id: "delete",
                title: AppStrings.localized("task.quantity.entry.editor.delete"),
                symbol: "trash",
                isDestructive: true
            ) { [weak self] in self?.confirmDelete(entry) }]))
        }
        return sections
    }

    override func save() {
        let store = context.store
        let taskTitle = store.task(for: progress.taskID)?.title ?? ""
        if let entry {
            guard let change = context.feedbackRouter.perform({
                try store.updateTaskQuantityEntry(entry, amount: draft.amount, recordedAt: draft.recordedAt)
            }) else { return }
            if change.before != change.after {
                let name = String(format: AppStrings.localized("undo.quantity.editedFormat"), taskTitle)
                context.registerUndo(name: name, about: entry.recordedAt, refusal: AppStrings.localized("undo.refused.recordChanged")) {
                    try $0.restoreTaskQuantityEntry(change)
                }
            }
            dismiss(animated: true)
        } else {
            guard let change = context.feedbackRouter.perform({
                try store.recordTaskQuantity(progress, amount: draft.amount, recordedAt: draft.recordedAt)
            }) else { return }
            context.registerUndo(
                name: String(format: AppStrings.localized("undo.quantity.recordedFormat"), taskTitle),
                about: draft.recordedAt,
                message: String(format: AppStrings.localized("undo.quantity.recordedToastFormat"), taskTitle),
                refusal: AppStrings.localized("undo.refused.recordChanged")
            ) { try $0.restoreTaskQuantityEntry(change) }
            dismiss(animated: true)
        }
    }

    private func confirmDelete(_ entry: TaskQuantityEntrySnapshot) {
        let taskTitle = context.store.task(for: progress.taskID)?.title ?? ""
        confirm(
            title: AppStrings.localized("task.quantity.entry.editor.deleteTitle"),
            message: AppStrings.localized("task.quantity.entry.editor.deleteMessage"),
            actionTitle: AppStrings.localized("task.quantity.entry.editor.deleteConfirm")
        ) { [weak self, context] in
            guard let self,
                  let change = context.feedbackRouter.perform({ try context.store.deleteTaskQuantityEntry(entry) })
            else { return }
            let name = String(format: AppStrings.localized("undo.quantity.deletedFormat"), taskTitle)
            let toastMessage = String(format: AppStrings.localized("undo.quantity.deletedToastFormat"), taskTitle)
            context.registerUndo(
                name: name,
                about: entry.recordedAt,
                message: toastMessage,
                refusal: AppStrings.localized("undo.refused.recordChanged")
            ) { try $0.restoreTaskQuantityEntry(change) }
            dismiss(animated: true)
        }
    }
}
