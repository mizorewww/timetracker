import Foundation
import SwiftData

/// Records, changes and deletes the amounts logged against a task's quantity
/// goal.
@MainActor
struct StoreScopedTaskQuantityEntryCommandCoordinator {
    let session: StoreMutationSession
    var deviceID = DeviceIdentity.current
    var nowProvider: () -> Date = Date.init

    /// Fails when the goal is no longer the one shown, as its unit may differ.
    func record(_ shown: TaskQuantityProgressSnapshot, amount: Int, recordedAt: Date) throws {
        try session.withFreshMutationContext { context in
            let goal = try recordableGoal(taskID: shown.taskID, amount: amount, in: context)
            guard goal.clientMutationID == shown.goalMutationID else {
                throw TaskQuantityEntryMutationError.quantityGoalChanged
            }
            context.insert(TaskQuantityEntry(
                id: UUID(),
                taskID: shown.taskID,
                amount: amount,
                recordedAt: recordedAt,
                createdAt: nowProvider(),
                deviceID: deviceID
            ))
        }
    }

    func update(_ shown: TaskQuantityEntrySnapshot, amount: Int, recordedAt: Date) throws {
        try session.withFreshMutationContext { context in
            let entry = try currentEntry(shown, in: context)
            _ = try recordableGoal(taskID: entry.taskID, amount: amount, in: context)
            entry.amount = amount
            entry.recordedAt = recordedAt
            entry.markMutated(at: mutationDate(after: entry.updatedAt), deviceID: deviceID)
        }
    }

    func delete(_ shown: TaskQuantityEntrySnapshot) throws {
        try session.withFreshMutationContext { context in
            let entry = try currentEntry(shown, in: context)
            entry.markMutated(at: mutationDate(after: entry.updatedAt), deviceID: deviceID)
            entry.deletedAt = entry.updatedAt
        }
    }

    private func mutationDate(after updatedAt: Date) -> Date {
        PersistentLWWMutationDate.strictlyDominating(preferred: nowProvider(), observed: updatedAt)
    }

    /// The stored entry, provided it is still what the editor was opened with.
    private func currentEntry(
        _ shown: TaskQuantityEntrySnapshot,
        in context: ModelContext
    ) throws -> TaskQuantityEntry {
        let entryID = shown.id
        let rows = try context.fetch(
            FetchDescriptor<TaskQuantityEntry>(predicate: #Predicate { $0.id == entryID })
        )
        guard let entry = rows.visibleDeduplicatedByID().first else {
            throw TaskQuantityEntryMutationError.entryUnavailable
        }
        guard entry.clientMutationID == shown.mutationID else {
            throw TaskQuantityEntryMutationError.entryChanged
        }
        return entry
    }

    private func recordableGoal(
        taskID: UUID,
        amount: Int,
        in context: ModelContext
    ) throws -> TaskQuantityGoal {
        guard TaskQuantityPolicy.valueRange.contains(amount) else {
            throw TaskQuantityEntryMutationError.invalidAmount
        }
        guard try SwiftDataTaskRepository(context: context, deviceID: deviceID).directWorkTask(id: taskID) != nil else {
            throw TaskQuantityEntryMutationError.taskUnavailable
        }
        let goalID = TaskProgressIdentity.quantityGoalID(taskID: taskID)
        let goals = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(predicate: #Predicate { $0.id == goalID })
        )
        guard let goal = goals.visibleDeduplicatedByID().first else {
            throw TaskQuantityEntryMutationError.quantityGoalUnavailable
        }
        return goal
    }
}
