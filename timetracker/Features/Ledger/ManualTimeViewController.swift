import UIKit

/// Adds time that was not tracked with a timer.
final class ManualTimeViewController: LedgerEditorViewController {
    private let initialDraft: ManualTimeDraft
    private var draft: ManualTimeDraft
    /// What the start keeps when it moves, in whole minutes as the start is then. The end may be nearer, since nothing ends in the future.
    private var duration: TimeInterval

    init(context: SceneContext, draft: ManualTimeDraft, edited: ManualTimeDraft? = nil) {
        initialDraft = draft
        let draft = edited ?? draft
        self.draft = draft
        duration = draft.endedAt.timeIntervalSince(draft.startedAt)
        super.init(context: context)
        title = AppStrings.addTime
    }

    override var hasUnsavedChanges: Bool {
        draft != initialDraft
    }

    override var unfinishedForm: UnfinishedDrafts.Form? {
        .manualTime(draft, from: initialDraft)
    }

    override var canSave: Bool {
        isValid(taskID: draft.taskID, start: draft.startedAt, end: draft.endedAt) && taskProblem == nil
    }

    private var taskProblem: String? {
        taskProblem(taskID: draft.taskID, startedAt: draft.startedAt)
    }

    override func save() {
        let taskTitle = draft.taskID.map { context.store.taskDisplay(for: $0).title } ?? ""
        let name = String(format: AppStrings.localized("undo.record.addedFormat"), taskTitle)
        let message = String(format: AppStrings.localized("undo.record.addedToastFormat"), taskTitle)
        if context.performRecordChange(
            name: name, about: draft.startedAt, toastMessage: message,
            operation: { try $0.saveManualTimeDraft(draft) }
        ) {
            dismiss(animated: true)
        }
    }

    private func moveStart(to start: Date) {
        draft.startedAt = start
        draft.endedAt = max(start, min(start.addingTimeInterval((duration / 60).rounded(.up) * 60), now))
    }

    private func moveEnd(to end: Date) {
        draft.endedAt = end
        duration = max(0, end.timeIntervalSince(draft.startedAt))
    }

    override func makeSections() -> [ListSection] {
        [
            ListSection(id: "assignment", header: AppStrings.localized("segment.assignment"), rows: [
                taskRow(selectedTaskID: draft.taskID) { [weak self] in self?.draft.taskID = $0 },
            ] + (taskProblem.map { [.message(id: "taskProblem", text: $0)] } ?? [])),
            ListSection(id: "time", header: AppStrings.localized("segment.time"), rows: [
                dateRow("segment.start", draft.startedAt) { [weak self] in self?.moveStart(to: $0) },
                dateRow("segment.end", draft.endedAt) { [weak self] in self?.moveEnd(to: $0) },
                durationRow(from: draft.startedAt, to: draft.endedAt),
            ] + timeProblemRows(from: draft.startedAt, to: draft.endedAt)
                + overlapRows(from: draft.startedAt, to: draft.endedAt)),
            noteSection(draft.note) { [weak self] in self?.draft.note = $0 },
        ]
    }
}
