import Foundation
import SwiftData

/// Saves the quantity goal and daily recurrence of a task draft inside the
/// transaction that saves the task.
nonisolated struct TaskDraftProgressMutationService {
    let context: ModelContext
    let deviceID: String

    func apply(
        _ draft: PreparedTaskProgressDraft,
        to taskID: UUID,
        now: Date
    ) throws -> Set<StoreDomainEvent> {
        try saveQuantityGoal(
            draft.quantityGoal,
            confirmsProgressReset: draft.confirmsQuantityProgressReset,
            taskID: taskID,
            now: now
        )
        return try TaskRecurrenceService(context: context, deviceID: deviceID, now: now)
            .save(draft.dailyRecurrence, templateTaskID: taskID)
    }
}
