import Foundation
import SwiftData

/// Saves the quantity goal and recurrence of a task draft inside the
/// transaction that saves the task.
nonisolated struct TaskDraftProgressMutationService {
    let context: ModelContext
    let deviceID: String

    func apply(
        _ draft: PreparedTaskProgressDraft,
        to taskID: UUID,
        restoringEntryIDs: Set<UUID>,
        now: Date
    ) throws -> EndedRecurrenceDay? {
        try saveQuantityGoal(draft.quantityGoal, taskID: taskID, restoringEntryIDs: restoringEntryIDs, now: now)
        return try TaskRecurrenceService(context: context, deviceID: deviceID, now: now)
            .save(draft.recurrence, templateTaskID: taskID).endedDay
    }
}
