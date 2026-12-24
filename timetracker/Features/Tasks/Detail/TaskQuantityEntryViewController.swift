import UIKit

/// The sheet that records progress towards a task's quantity goal, or changes
/// or deletes an earlier record.
final class TaskQuantityEntryViewController: EditorViewController {
    private struct Draft: Equatable {
        var amount: Int
        var recordedAt: Date
    }

    private let context: SceneContext
    private let progress: TaskQuantityProgressSnapshot
    /// Nil when adding one.
    private let entry: TaskQuantityEntrySnapshot?
    private let initialDraft: Draft
    private var draft: Draft

    init(context: SceneContext, progress: TaskQuantityProgressSnapshot, entry: TaskQuantityEntrySnapshot?) {
        self.context = context
        self.progress = progress
        self.entry = entry
        initialDraft = Draft(
            amount: entry?.amount ?? 0,
            recordedAt: entry?.recordedAt ?? Date()
        )
        draft = initialDraft
        super.init()
        title = AppStrings.localized(
            entry == nil ? "task.quantity.entry.editor.addTitle" : "task.quantity.entry.editor.editTitle"
        )
    }

    override var identifierPrefix: String? {
        "task.detail.quantity"
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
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
                identifier: "task.detail.quantity.amount",
                onChange: { [weak self] in
                    self?.draft.amount = $0
                    self?.reload()
                }
            ),
        ]
        if hasUnsavedChanges, isValid == false {
            rows.append(.message(
                id: "validation",
                text: TaskQuantityEntryMutationError.invalidAmount.localizedDescription,
                identifier: "task.detail.quantity.validation"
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
                identifier: "task.detail.quantity.date"
            ) { [weak self] in
                self?.draft.recordedAt = $0
                self?.reload()
            },
        ]
        var sections = [ListSection(
            id: "entry", header: AppStrings.localized("task.quantity.entry.editor.section"), rows: rows
        )]
        if let entry {
            sections.append(ListSection(id: "delete", rows: [.button(
                id: "delete",
                title: AppStrings.localized("task.quantity.entry.editor.delete"),
                symbol: "trash",
                isDestructive: true,
                identifier: "task.detail.quantity.delete"
            ) { [weak self] in self?.confirmDelete(entry) }]))
        }
        return sections
    }

    override func save() {
        let store = context.store
        run { [entry, draft, progress] in
            if let entry {
                try store.updateTaskQuantityEntry(entry, amount: draft.amount, recordedAt: draft.recordedAt)
            } else {
                try store.recordTaskQuantity(progress, amount: draft.amount, recordedAt: draft.recordedAt)
            }
        }
    }

    private func confirmDelete(_ entry: TaskQuantityEntrySnapshot) {
        confirm(
            title: AppStrings.localized("task.quantity.entry.editor.deleteTitle"),
            message: AppStrings.localized("task.quantity.entry.editor.deleteMessage"),
            actionTitle: AppStrings.localized("task.quantity.entry.editor.deleteConfirm"),
            actionIdentifier: "task.detail.quantity.delete.confirm"
        ) { [weak self, context] in
            self?.run { try context.store.deleteTaskQuantityEntry(entry) }
        }
    }

    /// Closes the sheet unless the command failed.
    private func run(_ command: () throws -> Void) {
        guard context.feedbackRouter.perform(command) != nil else { return }
        dismiss(animated: true)
    }
}
