import Foundation
import Observation

/// The edits of one task's checklist (and draft saving used by checklist & tests).
@MainActor
@Observable
final class TaskEditorSession {
    @ObservationIgnored let store: TimeTrackerStore

    var draft: TaskEditorDraft
    /// The stored task that `draft` was made from.
    private(set) var stored: TaskEditorDraft
    @ObservationIgnored var finishedPlaces = FinishedPlaces()

    init(store: TimeTrackerStore, initialDraft: TaskEditorDraft) {
        self.store = store
        draft = initialDraft
        stored = initialDraft
    }

    var hasUnsavedChanges: Bool {
        draft.hasChanges(from: stored)
    }

    var isValid: Bool {
        UserText.singleLine(draft.title).isEmpty == false
            && TaskProgressDraftPersistencePolicy.quantityValidationError(for: draft.quantityGoal) == nil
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
        ).taskID
        stored = saved
        synchronize()
        return taskID
    }
}
