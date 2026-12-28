import Foundation
import SwiftData

extension TimeTrackerStore {
    func editorDraft(for task: TaskNode) -> TaskEditorDraft {
        TaskEditorDraft(
            task: task,
            categoryID: taskCategoryIDByRootTaskID[task.id],
            checklistItems: checklistItems(for: task.id),
            visualByChecklistID: checklistDomainStore.visualByChecklistItemID,
            quantityGoal: taskQuantityGoals.first { $0.taskID == task.id },
            recurrenceRule: taskRecurrenceRules.first { $0.templateTaskID == task.id }
        )
    }

    /// Saves the edits that lead from `stored` to `draft`. The new-task editor
    /// selects the saved task and returns to its destination; the task page
    /// passes `selectsSavedTask: false` because it may save while the user is
    /// already navigating elsewhere.
    @discardableResult
    func saveTaskDraft(
        _ draft: TaskEditorDraft,
        from stored: TaskEditorDraft,
        returnDestination: DesktopDestination? = nil,
        selectsSavedTask: Bool = true
    ) throws -> UUID {
        let taskID = try performStoreCommand(
            eventsForOutcome: { _ in [.tasksChanged, .checklistChanged] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).save(draft: draft, from: stored) }
        )
        if selectsSavedTask {
            selectedTaskID = taskID
            createdTaskID = taskID
        }
        if let returnDestination {
            desktopDestination = returnDestination
        }
        return taskID
    }

    func archiveSelectedTask(taskID: UUID? = nil) throws {
        let targetID = taskID ?? selectedTaskID
        guard let targetID else { return }
        let wasSelected = selectedTaskID == targetID
        try archiveTasks(taskIDs: [targetID])
        if wasSelected {
            selectedTaskID = suggestedTasks.first { $0.id != targetID }?.id
        }
    }

    func archiveTasks(taskIDs: [UUID]) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).archive(taskIDs: taskIDs) }
        )
    }

    func unarchiveTask(taskID: UUID) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).unarchive(taskID: taskID) }
        )
        // A repeating task may have missed its current occurrence while archived.
        materializeCurrentTaskRecurrences()
    }

    func setTaskCompleted(taskID: UUID, isCompleted: Bool) throws {
        try setTasksCompleted(taskIDs: [taskID], isCompleted: isCompleted)
    }

    func setTasksCompleted(taskIDs: [UUID], isCompleted: Bool) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                    .setCompleted(taskIDs: taskIDs, isCompleted: isCompleted)
            }
        )
    }

    private func handleStoreScopedTaskLifecycleError(_ error: Error) {
        if error is TaskLifecycleMutationError || error is TaskRepositoryError {
            refreshStoreScopedTaskLifecycleReadModels()
        }
    }

    /// Converges every read model used by a task-lifecycle admission check
    /// after a fresh-context command rejects stale scene input.
    private func refreshStoreScopedTaskLifecycleReadModels() {
        refreshLoggingFailure(
            plan: StoreRefreshPlan(
                scopes: [.tasks, .ledgerVisible, .pomodoro, .checklist]
            )
        )
    }
}
