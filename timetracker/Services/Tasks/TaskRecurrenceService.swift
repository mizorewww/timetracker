import Foundation
import SwiftData

/// Daily recurrence inside one store transaction: a rule turns its task into a
/// template, and each local day generates one subtask from it.
///
/// Identities and timestamps derive from the rule and the day, so devices that
/// generate the same day independently write the same rows, and a device that
/// generates late never outranks an edit made elsewhere in the meantime.
nonisolated struct TaskRecurrenceService {
    let context: ModelContext
    let deviceID: String
    let now: Date

    /// Generates today's task for every active rule.
    func generateToday() throws -> Set<StoreDomainEvent> {
        let rules = try context.fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
            .filter(\.isEnabled)
        guard rules.isEmpty == false else { return [] }
        let templates = try Templates(context: context)
        return try rules.reduce(into: []) { events, rule in
            try events.formUnion(generateToday(rule, templates: templates))
        }
    }

    /// The latest task, on or before `now`'s day, of the rule that owns or made
    /// the given one, or the task itself. A late start from yesterday stays on
    /// yesterday's day.
    func latestTaskID(for taskID: UUID) throws -> UUID {
        let occurrences = try context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>())
            .visibleDeduplicatedByID()
            .filter { occurrence in
                let timeZone = TimeZone(identifier: occurrence.timeZoneIdentifier) ?? .current
                return occurrence.occurrenceDayKey <= TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
            }
        if let latest = occurrences
            .filter({ $0.templateTaskID == taskID })
            .max(by: { $0.occurrenceDayKey < $1.occurrenceDayKey })
        {
            return latest.generatedTaskID
        }
        return TaskTrackingAvailabilityService.latestDailyTaskIDByEarlierID(occurrences)[taskID] ?? taskID
    }

    /// Creates or updates the daily rule of a task. A rule can be paused but
    /// not removed or moved to other days, because its generated tasks remain.
    func save(_ draft: TaskDailyRecurrenceDraft?, templateTaskID: UUID) throws -> Set<StoreDomainEvent> {
        let ruleID = TaskProgressIdentity.recurrenceRuleID(templateTaskID: templateTaskID)
        let stored = try context.fetch(
            FetchDescriptor<TaskRecurrenceRule>(predicate: #Predicate { $0.id == ruleID })
        ).latestByID()[ruleID]
        let current = stored?.deletedAt == nil ? stored : nil
        guard let draft else {
            guard current == nil else {
                throw TaskProgressDraftMutationError.existingRecurrenceMustBePreserved
            }
            return []
        }

        let templates = try Templates(context: context)
        let rule: TaskRecurrenceRule
        if let current {
            guard current.startDayKey == draft.startDayKey,
                  current.timeZoneIdentifier == draft.timeZoneIdentifier
            else {
                throw TaskRecurrenceMutationError.immutableRuleConfiguration
            }
            rule = current
        } else {
            guard templates.eligibleTaskIDs.contains(templateTaskID) else {
                throw TaskRecurrenceMutationError.templateUnavailable
            }
            guard try context.taskIDsWithActiveWork().contains(templateTaskID) == false else {
                throw TaskRecurrenceMutationError.templateHasActiveWork
            }
            rule = TaskRecurrenceRule(
                templateTaskID: templateTaskID,
                startDayKey: draft.startDayKey,
                timeZoneIdentifier: draft.timeZoneIdentifier,
                deviceID: deviceID
            )
            context.insert(rule)
        }
        if current == nil || rule.isEnabled != draft.isEnabled {
            rule.isEnabled = draft.isEnabled
            rule.markMutated(
                at: PersistentLWWMutationDate.strictlyDominating(
                    preferred: now,
                    observed: [stored?.updatedAt].compactMap(\.self)
                ),
                deviceID: deviceID
            )
        }
        return rule.isEnabled ? try generateToday(rule, templates: templates) : []
    }

    private struct Templates {
        let tasks: [TaskNode]
        /// Tasks that can be repeated: available, and not generated themselves.
        let eligibleTaskIDs: Set<UUID>

        init(context: ModelContext) throws {
            tasks = try SwiftDataTaskRepository(context: context).allNodes()
            eligibleTaskIDs = try TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)
                .subtracting(context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>()).map(\.generatedTaskID))
        }
    }

    private func generateToday(_ rule: TaskRecurrenceRule, templates: Templates) throws -> Set<StoreDomainEvent> {
        guard rule.cadenceRaw == TaskRecurrenceCadence.daily.rawValue,
              let timeZone = TimeZone(identifier: rule.timeZoneIdentifier),
              templates.eligibleTaskIDs.contains(rule.templateTaskID),
              let template = templates.tasks.first(where: { $0.id == rule.templateTaskID })
        else {
            return []
        }
        let dayKey = TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
        guard dayKey >= rule.startDayKey,
              let startOfDay = TaskRecurrenceDayKey.date(from: dayKey, timeZone: timeZone)
        else {
            return []
        }
        let occurrence = TaskRecurrenceOccurrence(
            ruleID: rule.id,
            templateTaskID: template.id,
            occurrenceDayKey: dayKey,
            timeZoneIdentifier: rule.timeZoneIdentifier,
            deviceID: deviceID
        )
        // A deleted task of today leaves its tombstone, so it stays deleted.
        let taskID = occurrence.generatedTaskID
        let occurrenceID = occurrence.id
        guard templates.tasks.contains(where: { $0.id == taskID }) == false,
              try context.fetchCount(
                  FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.id == occurrenceID })
              ) == 0
        else {
            return []
        }

        occurrence.createdAt = startOfDay
        occurrence.updatedAt = startOfDay
        occurrence.clientMutationID = occurrence.id
        context.insert(occurrence)
        _ = try SwiftDataTaskRepository(context: context, deviceID: deviceID).createGeneratedRecurrenceTask(
            id: taskID,
            template: template,
            occurrenceDayKey: dayKey,
            createdAt: startOfDay
        )
        try copyQuantityGoal(from: template.id, to: taskID, createdAt: startOfDay)
        return [.tasksChanged]
    }

    private func copyQuantityGoal(from templateTaskID: UUID, to taskID: UUID, createdAt: Date) throws {
        let templateGoalID = TaskProgressIdentity.quantityGoalID(taskID: templateTaskID)
        guard let source = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(predicate: #Predicate { $0.id == templateGoalID })
        ).visibleDeduplicatedByID().first else {
            return
        }
        let goal = TaskQuantityGoal(
            taskID: taskID,
            targetAmount: source.targetAmount,
            unitLabel: source.unitLabel,
            deviceID: deviceID
        )
        goal.createdAt = createdAt
        goal.updatedAt = createdAt
        goal.clientMutationID = goal.id
        context.insert(goal)
    }
}
