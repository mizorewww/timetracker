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
        selectsSavedTask: Bool = true,
        restoringEntryIDs: Set<UUID> = []
    ) throws -> UUID {
        // Records and lines of its last day go over to a task that stops repeating.
        let stopsRepeating = stored.recurrence?.isEnabled == true && draft.recurrence?.isEnabled != true
        let taskID = try performStoreCommand(
            eventsForOutcome: { _ in stopsRepeating ? [.fullSync] : [.tasksChanged, .checklistChanged] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                .save(draft: draft, from: stored, restoringEntryIDs: restoringEntryIDs)
            }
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

    func archiveTasks(taskIDs: [UUID]) throws {
        let selected = selectedTaskID
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).archive(taskIDs: taskIDs) }
        )
        if let selected, visibleTaskIDs.contains(selected) == false {
            selectedTaskID = suggestedTasks.first?.id
        }
    }

    func unarchiveTasks(taskIDs: [UUID]) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).unarchive(taskIDs: taskIDs) }
        )
        // A repeating task may have missed its current occurrence while archived.
        materializeCurrentTaskRecurrences()
    }

    @discardableResult
    func setTasksCompleted(taskIDs: [UUID], isCompleted: Bool) throws -> CompletionChange {
        try performStoreCommand(
            eventsForOutcome: \.events,
            onError: handleStoreScopedTaskLifecycleError,
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                    .setCompleted(taskIDs: taskIDs, isCompleted: isCompleted)
            }
        )
    }

    @discardableResult
    func restoreCompletion(_ change: CompletionChange) throws -> CompletionChange {
        try performStoreCommand(
            eventsForOutcome: \.events,
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).restoreCompletion(change) }
        )
    }

    @discardableResult
    func deleteTasks(taskIDs: [UUID]) throws -> Date? {
        try performStoreCommand(
            eventsForOutcome: { $0 != nil ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).delete(taskIDs: taskIDs) }
        )
    }

    func restoreDeletedTasks(deletedAt: Date) throws {
        let restored = try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0).restoreDeleted(deletedAt: deletedAt)
            }
        )
        if restored {
            materializeCurrentTaskRecurrences()
        }
    }

    @discardableResult
    func moveTasks(
        taskIDs: [UUID],
        to destination: TaskMoveDestination,
        orderedDestinationIDs: [UUID]? = nil
    ) throws -> TaskMoveUndoSnapshot {
        try performStoreCommand(
            eventsForOutcome: { $0.isEmpty ? [] : [.tasksChanged] },
            onError: handleStoreScopedTaskLifecycleError,
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                    .move(taskIDs: taskIDs, to: destination, orderedDestinationIDs: orderedDestinationIDs)
            }
        )
    }

    func restoreTaskMove(_ snapshot: TaskMoveUndoSnapshot) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0).restoreMove(snapshot)
            }
        )
    }

    func reorderRootTasks(categoryID: UUID?, orderedIDs: [UUID]) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: {
                try StoreScopedTaskLifecycleCommandCoordinator(session: $0)
                    .reorderRootTasks(categoryID: categoryID, orderedIDs: orderedIDs)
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
