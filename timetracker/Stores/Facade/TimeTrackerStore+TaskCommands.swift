import Foundation
import SwiftData

extension TimeTrackerStore {
    func editorDraft(for task: TaskNode) -> TaskEditorDraft {
        TaskEditorDraft(
            task: task,
            categoryID: taskCategoryIDByRootTaskID[task.id],
            categoryAssignment: taskCategoryAssignmentByRootTaskID[task.id],
            checklistItems: checklistItems(for: task.id),
            visualByChecklistID: checklistDomainStore.visualByChecklistItemID,
            quantityGoal: taskQuantityGoals.first {
                $0.taskID == task.id
            },
            recurrenceRule: taskRecurrenceRules.first {
                $0.templateTaskID == task.id
            },
            quantityEntries: taskQuantityEntries.filter {
                $0.taskID == task.id
            }
        )
    }

    /// Saves an editor draft. The new-task editor selects the saved task and
    /// returns to its destination; detail autosave passes
    /// `selectsSavedTask: false` because it may commit while the user is
    /// already navigating elsewhere.
    func saveTaskDraftResult(
        _ draft: TaskEditorDraft,
        returnDestination: DesktopDestination? = nil,
        selectsSavedTask: Bool = true
    ) -> TaskDraftSaveResult {
        let sanitizedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitizedTitle.isEmpty else {
            return .failed(message: AppStrings.localized("task.nameRequired"))
        }
        do {
            let savedTaskID = try StoreScopedTaskLifecycleCommandCoordinator(
                session: requireMutationSession()
            ).save(
                draft: draft,
                sanitizedTitle: sanitizedTitle
            )
            finishStoreScopedMutation(events: [.tasksChanged, .checklistChanged])
            if selectsSavedTask {
                selectedTaskID = savedTaskID
                createdTaskID = savedTaskID
            }
            if let returnDestination {
                desktopDestination = returnDestination
            }
            return .saved(taskID: savedTaskID)
        } catch {
            if error is TaskLifecycleMutationError {
                refreshStoreScopedTaskLifecycleReadModels()
            }
            if error as? TaskLifecycleMutationError == .staleDraft {
                return .stale
            }
            return .failed(message: error.localizedDescription)
        }
    }

    func archiveSelectedTask(taskID: UUID? = nil) throws {
        let targetID = taskID ?? selectedTaskID
        guard let targetID else { return }
        let wasSelected = selectedTaskID == targetID
        try performStoreScopedTaskArchive(taskID: targetID)
        if wasSelected {
            selectedTaskID = suggestedTasks.first { $0.id != targetID }?.id
        }
    }

    func unarchiveTask(taskID: UUID) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).unarchive(taskID: taskID) }
        )
        // A daily task missed today's while it was archived.
        materializeCurrentDailyTaskRecurrences()
    }

    private func performStoreScopedTaskArchive(taskID: UUID) throws {
        try performStoreCommand(
            eventsForOutcome: { $0 ? [.tasksChanged] : [] },
            onError: handleStoreScopedTaskLifecycleError,
            command: { try StoreScopedTaskLifecycleCommandCoordinator(session: $0).archive(taskID: taskID) }
        )
    }

    private func handleStoreScopedTaskLifecycleError(_ error: Error) {
        if error is TaskLifecycleMutationError {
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
