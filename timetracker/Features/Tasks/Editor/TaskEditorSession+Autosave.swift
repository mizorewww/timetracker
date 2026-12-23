import Foundation

extension TaskEditorSession {
    /// Continues from what autosave just stored; anything typed meanwhile stays
    /// an unsaved change.
    func acceptAutosavedDraft(_ savedDraft: TaskEditorDraft, for taskID: UUID) -> Bool {
        guard savedDraft.taskID == taskID, let task = store.task(for: taskID) else { return false }
        let stored = store.editorDraft(for: task)
        // The next save deletes stored items this draft does not know.
        guard Set(stored.checklistItems.map(\.id)) == Set(savedDraft.checklistItems.map(\.id)) else { return false }
        var saved = savedDraft
        saved.baseline = stored.baseline
        saved.confirmsQuantityProgressReset = false
        draft.baseline = stored.baseline
        draft.confirmsQuantityProgressReset = false
        finishAutosaveRebase(savedBaseline: saved)
        return true
    }
}
