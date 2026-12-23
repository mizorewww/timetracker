import Foundation
import SwiftData

nonisolated extension TaskDraftProgressMutationService {
    func saveQuantityGoal(
        _ draft: TaskQuantityGoalDraft?,
        confirmsProgressReset: Bool,
        taskID: UUID,
        now: Date
    ) throws {
        let requestedTaskID = taskID
        let goalRows = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(
                predicate: #Predicate { $0.taskID == requestedTaskID }
            )
        )
        let goalID = TaskProgressIdentity.quantityGoalID(taskID: taskID)
        let requestedGoalID = goalID
        let identityRows = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(
                predicate: #Predicate { $0.id == requestedGoalID }
            )
        )
        let existing = identityRows.latestByID()[goalID]
        let entryRows = try context.fetch(
            FetchDescriptor<TaskQuantityEntry>(
                predicate: #Predicate { $0.taskID == requestedTaskID }
            )
        )
        let activeEntries = entryRows.visibleDeduplicatedByID().filter {
            $0.quantityGoalID == goalID
        }

        guard let draft else {
            guard let existing, existing.deletedAt == nil else { return }
            guard confirmsProgressReset else {
                throw TaskProgressDraftMutationError
                    .quantityGoalRemovalRequiresConfirmation
            }
            existing.markDeleted(at: now, deviceID: deviceID)
            activeEntries.forEach { $0.markDeleted(at: now, deviceID: deviceID) }
            return
        }

        let hasAmbiguousGoalClaim = goalRows.contains {
            $0.id != goalID
        } || identityRows.contains {
            $0.taskID != taskID
        }
        if hasAmbiguousGoalClaim ||
            existing == nil && (
                goalRows.isEmpty == false ||
                    entryRows.contains {
                        $0.quantityGoalID == goalID
                    }
            )
        {
            throw TaskProgressDraftMutationError.incompleteQuantityGraph
        }
        if unitChangeWouldReinterpretProgress(
            existing: existing,
            draft: draft,
            activeEntries: activeEntries
        ) {
            throw TaskProgressDraftMutationError
                .unitChangeRequiresProgressReset
        }

        if let existing {
            return update(existing, from: draft, activeEntries: activeEntries, now: now)
        }
        try insert(draft, taskID: taskID, now: now)
    }

    private func update(
        _ goal: TaskQuantityGoal,
        from draft: TaskQuantityGoalDraft,
        activeEntries: [TaskQuantityEntry],
        now: Date
    ) {
        let isUnchanged = goal.deletedAt == nil &&
            goal.targetAmount == draft.targetAmount &&
            goal.unitLabel == draft.unitLabel
        guard isUnchanged == false else { return }
        if goal.deletedAt != nil {
            activeEntries.forEach { $0.markDeleted(at: now, deviceID: deviceID) }
        }
        goal.targetAmount = draft.targetAmount
        goal.unitLabel = draft.unitLabel
        goal.deletedAt = nil
        goal.markMutated(at: now, deviceID: deviceID)
    }

    private func insert(
        _ draft: TaskQuantityGoalDraft,
        taskID: UUID,
        now: Date
    ) throws {
        let goal = TaskQuantityGoal(
            taskID: taskID,
            targetAmount: draft.targetAmount,
            unitLabel: draft.unitLabel,
            deviceID: deviceID
        )
        goal.createdAt = now
        goal.updatedAt = now
        goal.clientMutationID = UUID()
        context.insert(goal)
    }

    private func unitChangeWouldReinterpretProgress(
        existing: TaskQuantityGoal?,
        draft: TaskQuantityGoalDraft,
        activeEntries: [TaskQuantityEntry]
    ) -> Bool {
        guard let existing, existing.deletedAt == nil else { return false }
        return existing.unitLabel.trimmingCharacters(
            in: .whitespacesAndNewlines
        ) != draft.unitLabel && activeEntries.isEmpty == false
    }
}
