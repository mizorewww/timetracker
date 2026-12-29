import Foundation
import SwiftData

/// Prior and resulting state of one quantity entry mutation (`record`, `update`,
/// `delete`) so undo can verify nothing changed since and restore it.
nonisolated struct TaskQuantityEntryChange: Equatable, Sendable {
    struct Snapshot: Equatable, Sendable {
        let amount: Int
        let recordedAt: Date
        let deletedAt: Date?

        init(_ entry: TaskQuantityEntry) {
            amount = entry.amount
            recordedAt = entry.recordedAt
            deletedAt = entry.deletedAt
        }
    }

    let entryID: UUID
    let taskID: UUID
    /// Nil when the entry was newly recorded.
    let before: Snapshot?
    let after: Snapshot
}

/// Records, changes, deletes and restores the amounts logged against a task's
/// quantity goal.
@MainActor
struct StoreScopedTaskQuantityEntryCommandCoordinator {
    let session: StoreMutationSession

    /// Fails when the goal is no longer the one shown, as its unit may differ.
    @discardableResult
    func record(_ shown: TaskQuantityProgressSnapshot, amount: Int, recordedAt: Date) throws -> TaskQuantityEntryChange {
        try session.withFreshMutationContext { context in
            let goal = try recordableGoal(taskID: shown.taskID, amount: amount, in: context)
            guard goal.clientMutationID == shown.goalMutationID else {
                throw TaskQuantityEntryMutationError.quantityGoalChanged
            }
            let entry = TaskQuantityEntry(
                id: UUID(),
                taskID: shown.taskID,
                amount: amount,
                recordedAt: recordedAt,
                createdAt: Date(),
                deviceID: DeviceIdentity.current
            )
            context.insert(entry)
            return TaskQuantityEntryChange(entryID: entry.id, taskID: entry.taskID, before: nil, after: .init(entry))
        }
    }

    @discardableResult
    func update(_ shown: TaskQuantityEntrySnapshot, amount: Int, recordedAt: Date) throws -> TaskQuantityEntryChange {
        try session.withFreshMutationContext { context in
            let entry = try currentEntry(shown, in: context)
            _ = try recordableGoal(taskID: entry.taskID, amount: amount, in: context)
            let before = TaskQuantityEntryChange.Snapshot(entry)
            entry.amount = amount
            entry.recordedAt = recordedAt
            entry.markMutated(at: Date(), deviceID: DeviceIdentity.current)
            return TaskQuantityEntryChange(entryID: entry.id, taskID: entry.taskID, before: before, after: .init(entry))
        }
    }

    @discardableResult
    func delete(_ shown: TaskQuantityEntrySnapshot) throws -> TaskQuantityEntryChange {
        try session.withFreshMutationContext { context in
            let entry = try currentEntry(shown, in: context)
            let before = TaskQuantityEntryChange.Snapshot(entry)
            entry.markDeleted(at: Date(), deviceID: DeviceIdentity.current)
            return TaskQuantityEntryChange(entryID: entry.id, taskID: entry.taskID, before: before, after: .init(entry))
        }
    }

    /// Restores a quantity entry only when it still holds its post-change values.
    @discardableResult
    func restore(_ change: TaskQuantityEntryChange) throws -> Bool {
        try session.withFreshMutationContext { context in
            let entryID = change.entryID
            let rows = try context.fetch(
                FetchDescriptor<TaskQuantityEntry>(predicate: #Predicate { $0.id == entryID })
            )
            guard let entry = rows.deduplicatedByID().first,
                  TaskQuantityEntryChange.Snapshot(entry) == change.after
            else {
                return false
            }
            let now = Date()
            if let before = change.before {
                entry.amount = before.amount
                entry.recordedAt = before.recordedAt
                entry.deletedAt = before.deletedAt
                entry.markMutated(at: now, deviceID: DeviceIdentity.current)
            } else {
                entry.markDeleted(at: now, deviceID: DeviceIdentity.current)
            }
            return true
        }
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
        guard try SwiftDataTaskRepository(context: context).directWorkTask(id: taskID) != nil else {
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
