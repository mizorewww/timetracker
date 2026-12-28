import Foundation
import SwiftData

/// Recurrence inside one store transaction: a rule turns its task into a
/// template, and each scheduled day generates one subtask from it.
///
/// Identities and timestamps derive from the rule and the day, so devices that
/// generate the same occurrence independently write the same rows, and a device
/// that generates late never outranks an edit made elsewhere in the meantime.
nonisolated struct TaskRecurrenceService {
    let context: ModelContext
    let deviceID: String
    let now: Date

    /// Generates the most recent scheduled task on or before today for every
    /// active rule, provided it is not earlier than `startDayKey`.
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

    /// The latest task of the recurrence rule that made the given one, or the
    /// task itself.
    func latestTaskID(for taskID: UUID) throws -> UUID {
        let occurrences = try context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>())
        return TaskTrackingAvailabilityService.latestRecurrenceTaskIDByEarlierID(occurrences)[taskID] ?? taskID
    }

    /// Creates, updates, disables, or removes the recurrence rule of a task.
    ///
    /// Passing `nil` or `isEnabled == false` means "does not repeat": a rule
    /// that has already generated occurrences is disabled (row preserved); one
    /// that has never generated any is soft-deleted so the task returns to an
    /// ordinary task. Re-enabling later revives the tombstoned row with a
    /// strictly dominating timestamp.
    func save(_ draft: TaskRecurrenceDraft?, templateTaskID: UUID) throws -> Set<StoreDomainEvent> {
        let ruleID = TaskProgressIdentity.recurrenceRuleID(templateTaskID: templateTaskID)
        let storedRows = try context.fetch(
            FetchDescriptor<TaskRecurrenceRule>(predicate: #Predicate { $0.id == ruleID })
        )
        let stored = storedRows.latestByID()[ruleID]
        let current = stored?.deletedAt == nil ? stored : nil
        let dominatingDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: storedRows.map(\.updatedAt)
        )

        guard let draft, draft.isEnabled else {
            guard let current else { return [] }
            let hasGeneratedOccurrences = try context.fetchCount(
                FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.ruleID == ruleID })
            ) > 0
            if hasGeneratedOccurrences {
                if current.isEnabled {
                    current.isEnabled = false
                    current.markMutated(at: dominatingDate, deviceID: deviceID)
                }
            } else {
                current.isEnabled = false
                current.markDeleted(at: dominatingDate, deviceID: deviceID)
            }
            return []
        }

        let normalized = draft.normalized()
        guard TaskRecurrenceDayKey.isCanonical(normalized.startDayKey) else {
            throw TaskRecurrenceMutationError.invalidStartDay
        }
        guard let timeZone = TimeZone(identifier: normalized.timeZoneIdentifier) else {
            throw TaskRecurrenceMutationError.invalidTimeZone
        }

        let templates = try Templates(context: context)
        let template = templates.tasks.first(where: { $0.id == templateTaskID })
        let rule: TaskRecurrenceRule
        if let current {
            let scheduleChanged = current.cadenceRaw != normalized.cadence.rawValue
                || current.interval != normalized.interval
                || current.weekdayMask != normalized.weekdayMask

            rule = current
            if scheduleChanged {
                let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
                rule.cadenceRaw = normalized.cadence.rawValue
                rule.interval = normalized.interval
                rule.weekdayMask = normalized.weekdayMask
                rule.startDayKey = Self.effectiveStartDayKey(base: todayKey, template: template)
                rule.timeZoneIdentifier = normalized.timeZoneIdentifier
                rule.isEnabled = true
                rule.markMutated(at: dominatingDate, deviceID: deviceID)
            } else if rule.isEnabled == false {
                rule.isEnabled = true
                rule.markMutated(at: dominatingDate, deviceID: deviceID)
            }
        } else {
            guard templates.eligibleTaskIDs.contains(templateTaskID) else {
                throw TaskRecurrenceMutationError.templateUnavailable
            }
            guard try context.taskIDsWithActiveWork().contains(templateTaskID) == false else {
                throw TaskRecurrenceMutationError.templateHasActiveWork
            }
            let startDayKey = Self.effectiveStartDayKey(base: normalized.startDayKey, template: template)
            if let stored {
                // Revive the tombstoned rule row in place with a strictly dominating timestamp.
                rule = stored
                rule.deletedAt = nil
                rule.cadenceRaw = normalized.cadence.rawValue
                rule.interval = normalized.interval
                rule.weekdayMask = normalized.weekdayMask
                rule.startDayKey = startDayKey
                rule.timeZoneIdentifier = normalized.timeZoneIdentifier
                rule.isEnabled = true
                rule.markMutated(at: dominatingDate, deviceID: deviceID)
            } else {
                rule = TaskRecurrenceRule(
                    templateTaskID: templateTaskID,
                    startDayKey: startDayKey,
                    timeZoneIdentifier: normalized.timeZoneIdentifier,
                    cadence: normalized.cadence,
                    interval: normalized.interval,
                    weekdayMask: normalized.weekdayMask,
                    deviceID: deviceID
                )
                rule.isEnabled = true
                rule.markMutated(at: dominatingDate, deviceID: deviceID)
                context.insert(rule)
            }
        }
        return try generateToday(rule, templates: templates)
    }

    /// Marks or unmarks the latest occurrence of a rule as skipped without
    /// touching `completedAt`.
    func setOccurrenceSkipped(taskID: UUID, isSkipped: Bool) throws -> Bool {
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let liveTaskIDs = try Set(taskRepository.allNodes().map(\.id))
        guard liveTaskIDs.contains(taskID) else {
            throw TaskRecurrenceMutationError.occurrenceCannotSkip
        }
        let occurrences = try context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>())
            .visibleDeduplicatedByID()
            .filter { liveTaskIDs.contains($0.generatedTaskID) }
        guard let target = occurrences.first(where: { $0.generatedTaskID == taskID }) else {
            throw TaskRecurrenceMutationError.occurrenceCannotSkip
        }
        let latest = occurrences
            .filter { $0.ruleID == target.ruleID }
            .max(by: { $0.occurrenceDayKey < $1.occurrenceDayKey })
        guard latest?.id == target.id else {
            throw TaskRecurrenceMutationError.occurrenceCannotSkip
        }
        guard (target.skippedAt != nil) != isSkipped else {
            return false
        }
        target.skippedAt = isSkipped ? now : nil
        target.markMutated(at: now, deviceID: deviceID)
        return true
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

    private static func effectiveStartDayKey(base: String, template: TaskNode?) -> String {
        guard let taskStartDayKey = template?.startDayKey,
              TaskRecurrenceDayKey.isCanonical(taskStartDayKey),
              taskStartDayKey > base
        else {
            return base
        }
        return taskStartDayKey
    }

    private func generateToday(_ rule: TaskRecurrenceRule, templates: Templates) throws -> Set<StoreDomainEvent> {
        guard let schedule = TaskRecurrenceSchedule(rule: rule),
              templates.eligibleTaskIDs.contains(rule.templateTaskID),
              let template = templates.tasks.first(where: { $0.id == rule.templateTaskID })
        else {
            return []
        }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: schedule.timeZone)
        guard let dayKey = schedule.latestOccurrence(onOrBefore: todayKey),
              dayKey >= rule.startDayKey,
              let startOfDay = TaskRecurrenceDayKey.date(from: dayKey, timeZone: schedule.timeZone)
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
        // A deleted task of that day leaves its tombstone, so it stays deleted.
        let taskID = occurrence.generatedTaskID
        let occurrenceID = occurrence.id
        guard templates.tasks.contains(where: { $0.id == taskID }) == false,
              try context.fetchCount(
                  FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == taskID })
              ) == 0,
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
