import UIKit

/// Adds time that was not tracked with a timer.
final class ManualTimeViewController: LedgerEditorViewController {
    private let initialDraft: ManualTimeDraft
    private var draft: ManualTimeDraft

    init(context: SceneContext, draft: ManualTimeDraft) {
        initialDraft = draft
        self.draft = draft
        super.init(context: context)
        title = AppStrings.localized("manual.title")
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var canSave: Bool {
        isValid(taskID: draft.taskID, start: draft.startedAt, end: draft.endedAt, note: draft.note)
    }

    override func save() {
        if context.feedbackRouter.perform({ try context.store.saveManualTimeDraft(draft) }) != nil {
            dismiss(animated: true)
        }
    }

    override func makeSections() -> [ListSection] {
        [
            ListSection(id: "assignment", header: AppStrings.localized("segment.assignment"), rows: [
                taskRow(selectedTaskID: draft.taskID) { [weak self] in self?.draft.taskID = $0 },
            ]),
            ListSection(id: "time", header: AppStrings.localized("segment.time"), rows: [
                dateRow("segment.start", draft.startedAt) { [weak self] in self?.draft.startedAt = $0 },
                dateRow("segment.end", draft.endedAt) { [weak self] in self?.draft.endedAt = $0 },
                durationRow(from: draft.startedAt, to: draft.endedAt),
            ] + timeProblemRows(from: draft.startedAt, to: draft.endedAt)),
            noteSection(draft.note, identifier: "manualTime.note") { [weak self] in self?.draft.note = $0 },
        ]
    }
}
