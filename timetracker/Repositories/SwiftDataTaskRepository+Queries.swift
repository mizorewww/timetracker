import Foundation
import SwiftData

nonisolated extension SwiftDataTaskRepository {
    func allNodes() throws -> [TaskNode] {
        try context.fetch(FetchDescriptor<TaskNode>())
            .visibleDeduplicatedByID()
            .sorted(byKey: \.siblingOrderKey, by: <)
    }

    func task(id: UUID) throws -> TaskNode? {
        let taskID = id
        let descriptor = FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == taskID })
        return try context.fetch(descriptor).visibleDeduplicatedByID().first
    }

    /// Resolves admission for one concrete work target without materializing
    /// unrelated task, recurrence, or occurrence rows.
    func directWorkTask(id: UUID) throws -> TaskNode? {
        let branch = try lineage(of: id)
        guard let task = branch.first else { return nil }
        let rules = try taskRecurrenceRules(taskID: id)
        // The rule of these occurrences has not synced yet.
        if rules.isEmpty, try taskRecurrenceOccurrences(templateTaskID: id).isEmpty == false { return nil }
        return try TaskTrackingAvailabilityService.directWorkTaskIDs(
            tasks: branch,
            recurrenceRules: rules,
            recurrenceOccurrences: taskRecurrenceOccurrences(generatedTaskID: id)
        ).contains(id) ? task : nil
    }

    /// For commands: a day that is missing is generated when it is asked for.
    func recordTaskRule() throws -> RecordTaskRule {
        let tasks = try allNodes(), recurrence = TaskRecurrenceService(context: context, deviceID: deviceID, now: Date())
        return try RecordTaskRule(
            taskByID: Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) }), recurrence: recurrenceFacts(tasks: tasks), generate: { try recurrence.generateDay($0, on: $1).task }
        )
    }

    /// Why `directWorkTask` has none.
    func trackingObstacle(id: UUID) throws -> TaskTrackingObstacle {
        let branch = try lineage(of: id)
        guard let task = branch.first else { return .deleted }
        if branch.contains(where: \.isArchivedForLifecycle) { return .archived }
        if task.isCompleted { return .completed }
        return try taskRecurrenceOccurrences(generatedTaskID: id).contains { $0.skippedAt != nil } ? .skippedDay : .noTaskOnDay
    }

    /// The task and those above it.
    private func lineage(of id: UUID) throws -> [TaskNode] {
        var branch: [TaskNode] = []
        var next: UUID? = id
        while let id = next, branch.contains(where: { $0.id == id }) == false, let task = try task(id: id) {
            branch.append(task)
            next = task.parentID
        }
        return branch
    }

    func deletedTaskIDs() throws -> Set<UUID> {
        try Set(
            context.fetch(FetchDescriptor<TaskNode>())
                .latestByID().values
                .filter { $0.deletedAt != nil }
                .map(\.id)
        )
    }

    func taskRecurrenceRules() throws -> [TaskRecurrenceRule] {
        try context.fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
            .sorted(by: persistentIdentityOrder)
    }

    func taskRecurrenceOccurrences() throws -> [TaskRecurrenceOccurrence] {
        try context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>())
            .visibleDeduplicatedByID()
            .sorted(by: persistentIdentityOrder)
    }

    /// With `now`, as it was then: a command that arrives late does not reach
    /// the days that began after it.
    func recurrenceFacts(tasks: [TaskNode]? = nil, at now: Date? = nil) throws -> TaskRecurrenceFacts {
        try TaskRecurrenceFacts(
            tasks: tasks ?? allNodes(),
            deletedTaskIDs: deletedTaskIDs(),
            rules: taskRecurrenceRules(),
            occurrences: taskRecurrenceOccurrences().filter { occurrence in
                guard let now else { return true }
                let timeZone = TimeZone(identifier: occurrence.timeZoneIdentifier) ?? .current
                return occurrence.occurrenceDayKey <= TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
            }
        )
    }

    func taskQuantityGoals() throws -> [TaskQuantityGoal] {
        try context.fetch(FetchDescriptor<TaskQuantityGoal>())
            .visibleDeduplicatedByID()
            .sorted(by: persistentIdentityOrder)
    }

    func deletedTaskQuantityGoalIDs() throws -> Set<UUID> {
        try Set(
            context.fetch(FetchDescriptor<TaskQuantityGoal>())
                .latestByID().values
                .filter { $0.deletedAt != nil }
                .map(\.id)
        )
    }

    func taskQuantityEntries() throws -> [TaskQuantityEntry] {
        try context.fetch(FetchDescriptor<TaskQuantityEntry>())
            .visibleDeduplicatedByID()
            .sorted {
                if $0.recordedAt != $1.recordedAt {
                    return $0.recordedAt < $1.recordedAt
                }
                return persistentIdentityOrder($0, $1)
            }
    }

    func taskRecurrenceRules(taskID: UUID) throws -> [TaskRecurrenceRule] {
        let descriptor = FetchDescriptor<TaskRecurrenceRule>(predicate: #Predicate { $0.templateTaskID == taskID })
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    /// The generated occurrences of a repeating task template.
    func taskRecurrenceOccurrences(templateTaskID: UUID) throws -> [TaskRecurrenceOccurrence] {
        let descriptor = FetchDescriptor<TaskRecurrenceOccurrence>(
            predicate: #Predicate { $0.templateTaskID == templateTaskID }
        )
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    func taskRecurrenceOccurrences(generatedTaskID: UUID) throws -> [TaskRecurrenceOccurrence] {
        let descriptor = FetchDescriptor<TaskRecurrenceOccurrence>(
            predicate: #Predicate { $0.generatedTaskID == generatedTaskID }
        )
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    func taskQuantityGoals(taskID: UUID) throws -> [TaskQuantityGoal] {
        let descriptor = FetchDescriptor<TaskQuantityGoal>(predicate: #Predicate { $0.taskID == taskID })
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    func taskQuantityEntries(taskID: UUID) throws -> [TaskQuantityEntry] {
        let descriptor = FetchDescriptor<TaskQuantityEntry>(predicate: #Predicate { $0.taskID == taskID })
        return try context.fetch(descriptor).visibleDeduplicatedByID()
    }

    private func persistentIdentityOrder<Model: PersistentUUIDModel>(
        _ lhs: Model,
        _ rhs: Model
    ) -> Bool {
        lhs.id < rhs.id
    }
}
