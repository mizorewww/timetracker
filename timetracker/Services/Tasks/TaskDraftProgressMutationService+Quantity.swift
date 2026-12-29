import Foundation
import SwiftData

nonisolated extension TaskDraftProgressMutationService {
    /// `restoringEntryIDs` are the amounts that clearing the goal deleted with
    /// it, when undo brings the goal back.
    func saveQuantityGoal(
        _ draft: TaskQuantityGoalDraft?,
        taskID: UUID,
        restoringEntryIDs: Set<UUID> = [],
        now: Date
    ) throws {
        let requestedTaskID = taskID
        let goalID = TaskProgressIdentity.quantityGoalID(taskID: taskID)
        let requestedGoalID = goalID
        let goalRows = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(
                predicate: #Predicate { $0.id == requestedGoalID }
            )
        )
        let existing = goalRows.latestByID()[goalID]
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
            existing.markDeleted(at: now, deviceID: deviceID)
            activeEntries.forEach { $0.markDeleted(at: now, deviceID: deviceID) }
            return
        }

        // Amounts without their goal: it has not synced yet.
        if existing == nil, entryRows.contains(where: { $0.quantityGoalID == goalID }) {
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
            if existing.deletedAt != nil {
                for entry in entryRows.latestByID().values
                    where restoringEntryIDs.contains(entry.id) && entry.deletedAt != nil
                {
                    entry.deletedAt = nil
                    entry.markMutated(at: now, deviceID: deviceID)
                }
            }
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

    static func unitChangeWouldReinterpretProgress(
        oldUnitLabel: String,
        newUnitLabel: String,
        hasActiveEntries: Bool
    ) -> Bool {
        oldUnitLabel.trimmingCharacters(in: .whitespacesAndNewlines) != newUnitLabel && hasActiveEntries
    }

    private func unitChangeWouldReinterpretProgress(
        existing: TaskQuantityGoal?,
        draft: TaskQuantityGoalDraft,
        activeEntries: [TaskQuantityEntry]
    ) -> Bool {
        guard let existing, existing.deletedAt == nil else { return false }
        return Self.unitChangeWouldReinterpretProgress(
            oldUnitLabel: existing.unitLabel,
            newUnitLabel: draft.unitLabel,
            hasActiveEntries: activeEntries.isEmpty == false
        )
    }
}
