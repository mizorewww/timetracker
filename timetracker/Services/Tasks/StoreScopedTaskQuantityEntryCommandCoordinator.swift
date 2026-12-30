import Foundation
import SwiftData

/// Prior and resulting state of one quantity entry mutation (`record`, `update`,
/// `delete`) so undo can verify nothing changed since and restore it.
nonisolated struct TaskQuantityEntryChange: Equatable, Sendable {
    struct Snapshot: Equatable, Sendable {
        let taskID: UUID
        let quantityGoalID: UUID
        let amount: Int
        let recordedAt: Date
        let deletedAt: Date?

        init(_ entry: TaskQuantityEntry) {
            taskID = entry.taskID
            quantityGoalID = entry.quantityGoalID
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
    /// The day of a repeating task that had to be generated for it.
    var generatedDays: Set<UUID> = []
}

/// Records, changes, deletes and restores the amounts logged against a task's
/// quantity goal.
@MainActor
struct StoreScopedTaskQuantityEntryCommandCoordinator {
    let session: StoreMutationSession

    /// A repeating task has a goal for each day, and the amount goes to that of
    /// `recordedAt`. Fails when it is not counted as the goal shown was.
    @discardableResult
    func record(_ shown: TaskQuantityProgressSnapshot, amount: Int, recordedAt: Date) throws -> TaskQuantityEntryChange {
        try session.withFreshMutationContext { context in
            try Self.check(amount, recordedAt: recordedAt)
            guard try Self.goal(taskID: shown.taskID, in: context).clientMutationID == shown.goalMutationID else {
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
            let goal = try Self.assign(entry, rule: SwiftDataTaskRepository(context: context).recordTaskRule(), in: context)
            guard goal.unitLabel == shown.unitLabel else { throw TaskQuantityEntryMutationError.quantityGoalChanged }
            return TaskQuantityEntryChange(entryID: entry.id, taskID: entry.taskID, before: nil, after: .init(entry), generatedDays: Self.recurrence(context).generatedDays)
        }
    }

    @discardableResult
    func update(_ shown: TaskQuantityEntrySnapshot, amount: Int, recordedAt: Date) throws -> TaskQuantityEntryChange {
        try session.withFreshMutationContext { context in
            let entry = try currentEntry(shown, in: context)
            try Self.check(amount, recordedAt: recordedAt == entry.recordedAt ? nil : recordedAt)
            let before = TaskQuantityEntryChange.Snapshot(entry), rule = try SwiftDataTaskRepository(context: context).recordTaskRule()
            entry.amount = amount
            entry.recordedAt = recordedAt
            if rule.isAsked(for: entry.taskID, replacing: entry.taskID, from: before.recordedAt, to: recordedAt) {
                try Self.assign(entry, rule: rule, in: context)
            }
            entry.markMutated(at: Date(), deviceID: DeviceIdentity.current)
            return TaskQuantityEntryChange(entryID: entry.id, taskID: entry.taskID, before: before, after: .init(entry), generatedDays: Self.recurrence(context).generatedDays)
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
                entry.taskID = before.taskID
                entry.quantityGoalID = before.quantityGoalID
                entry.amount = before.amount
                entry.recordedAt = before.recordedAt
                entry.deletedAt = before.deletedAt
                entry.markMutated(at: now, deviceID: DeviceIdentity.current)
            } else {
                entry.markDeleted(at: now, deviceID: DeviceIdentity.current)
            }
            try Self.recurrence(context).removeDays(change.generatedDays)
            return true
        }
    }

    private static func recurrence(_ context: ModelContext) -> TaskRecurrenceService {
        TaskRecurrenceService(context: context, deviceID: DeviceIdentity.current, now: Date())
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

    /// `recordedAt` when it is new.
    static func check(_ amount: Int, recordedAt: Date?) throws {
        guard TaskQuantityPolicy.valueRange.contains(amount) else { throw TaskQuantityEntryMutationError.invalidAmount }
        if let recordedAt, recordedAt > Date() { throw TaskQuantityEntryMutationError.futureTime }
    }

    /// Gives an amount to the goal of its task, by the same rule as past time.
    @discardableResult
    static func assign(_ entry: TaskQuantityEntry, rule: RecordTaskRule, in context: ModelContext) throws -> TaskQuantityGoal {
        guard let task = try rule.task(for: entry.taskID, startingAt: entry.recordedAt) else {
            throw TaskQuantityEntryMutationError.taskUnavailable
        }
        let goal = try goal(taskID: task.id, in: context)
        entry.taskID = task.id
        entry.quantityGoalID = goal.id
        return goal
    }

    private static func goal(taskID: UUID, in context: ModelContext) throws -> TaskQuantityGoal {
        let goalID = TaskProgressIdentity.quantityGoalID(taskID: taskID)
        guard let goal = try context.fetch(FetchDescriptor<TaskQuantityGoal>(predicate: #Predicate { $0.id == goalID }))
            .visibleDeduplicatedByID().first
        else { throw TaskQuantityEntryMutationError.quantityGoalUnavailable }
        return goal
    }
}
