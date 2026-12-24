import Foundation
import Observation

/// The edits of one task, new or stored.
@MainActor
@Observable
final class TaskEditorSession {
    @ObservationIgnored let store: TimeTrackerStore

    var draft: TaskEditorDraft
    /// The stored task that `draft` was made from.
    private(set) var stored: TaskEditorDraft

    init(store: TimeTrackerStore, initialDraft: TaskEditorDraft) {
        self.store = store
        draft = initialDraft
        stored = initialDraft
    }

    var titleError: MissingNameError? {
        UserText.singleLine(draft.title).isEmpty ? .task : nil
    }

    var hasUnsavedChanges: Bool {
        draft.hasChanges(from: stored)
    }

    var isValid: Bool {
        titleError == nil && TaskProgressDraftPersistencePolicy.quantityValidationError(for: draft.quantityGoal) == nil
    }

    /// Takes over what changed elsewhere.
    func synchronize() {
        guard let task = draft.taskID.flatMap(store.task(for:)) else { return }
        let latest = store.editorDraft(for: task)
        guard latest != stored else { return }
        draft = draft.rebased(from: stored, onto: latest)
        stored = latest
    }

    @discardableResult
    func save(
        returnDestination: TimeTrackerStore.DesktopDestination? = nil, selectsSavedTask: Bool = true
    ) throws -> UUID {
        let saved = draft.normalized(over: stored)
        let taskID = try store.saveTaskDraft(
            draft, from: stored, returnDestination: returnDestination, selectsSavedTask: selectsSavedTask
        )
        stored = saved
        synchronize()
        return taskID
    }

    func setDailyRecurrenceEnabled(_ isEnabled: Bool) {
        if var rule = stored.dailyRecurrence {
            rule.isEnabled = isEnabled
            draft.dailyRecurrence = rule
        } else {
            draft.dailyRecurrence = isEnabled ? TaskDailyRecurrenceDraft() : nil
        }
    }
}
