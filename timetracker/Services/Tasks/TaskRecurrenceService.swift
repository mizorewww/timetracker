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
    /// active rule, provided it is not earlier than `startDayKey`. The tasks of
    /// `startedRuleIDs` just began to repeat.
    func generateToday(startedRuleIDs: Set<UUID> = []) throws -> Set<StoreDomainEvent> {
        let rules = try context.fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
            .filter(\.isEnabled)
        guard rules.isEmpty == false else { return [] }
        let templates = try Templates(context: context)
        return try rules.reduce(into: []) { events, rule in
            try events.formUnion(generateToday(rule, templates: templates, isStart: startedRuleIDs.contains(rule.id)))
        }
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
        let startsRepeating = current?.isEnabled != true
        let dominatingDate = PersistentLWWMutationDate.strictlyDominating(
            preferred: now,
            observed: storedRows.map(\.updatedAt)
        )

        guard let draft, draft.isEnabled else {
            guard let current else { return [] }
            if current.isEnabled { try endLastDay(of: templateTaskID) }
            let hasGeneratedOccurrences = try context.fetch(
                FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.ruleID == ruleID })
            ).visibleDeduplicatedByID().isEmpty == false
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
        guard TimeZone(identifier: normalized.timeZoneIdentifier) != nil else {
            throw TaskRecurrenceMutationError.invalidTimeZone
        }

        if startsRepeating, try context.taskIDsWithActiveWork().contains(templateTaskID) {
            throw TaskRecurrenceMutationError.templateHasActiveWork
        }
        let templates = try Templates(context: context)
        let rule: TaskRecurrenceRule
        if let current {
            let scheduleChanged = current.cadenceRaw != normalized.cadence.rawValue
                || current.interval != normalized.interval
                || current.weekdayMask != normalized.weekdayMask
                || current.startDayKey != normalized.startDayKey
                || current.timeZoneIdentifier != normalized.timeZoneIdentifier

            rule = current
            if scheduleChanged {
                rule.cadenceRaw = normalized.cadence.rawValue
                rule.interval = normalized.interval
                rule.weekdayMask = normalized.weekdayMask
                rule.startDayKey = normalized.startDayKey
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
            if let stored {
                // Revive the tombstoned rule row in place with a strictly dominating timestamp.
                rule = stored
                rule.deletedAt = nil
                rule.cadenceRaw = normalized.cadence.rawValue
                rule.interval = normalized.interval
                rule.weekdayMask = normalized.weekdayMask
                rule.startDayKey = normalized.startDayKey
                rule.timeZoneIdentifier = normalized.timeZoneIdentifier
                rule.isEnabled = true
                rule.markMutated(at: dominatingDate, deviceID: deviceID)
            } else {
                rule = TaskRecurrenceRule(
                    templateTaskID: templateTaskID,
                    startDayKey: normalized.startDayKey,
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
        return try generateToday(rule, templates: templates, isStart: startsRepeating)
    }

    /// A task that stops repeating is as done as its last day was. Today's goes
    /// on as the task itself, so that no second one is left behind and every
    /// page shows the same: its records keep everything but the task they name.
    func endLastDay(of templateTaskID: UUID) throws {
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        guard let day = try taskRepository.recurrenceFacts().latestOccurrence(of: templateTaskID),
              let task = try taskRepository.task(id: day.generatedTaskID),
              let template = try taskRepository.task(id: templateTaskID)
        else { return }
        if template.completedAt != task.completedAt {
            template.completedAt = task.completedAt
            template.markMutated(at: now, deviceID: deviceID)
        }

        let dayTaskID = task.id
        let today = TaskRecurrenceDayKey.value(for: now, timeZone: TimeZone(identifier: day.timeZoneIdentifier) ?? .current)
        let isCurrent = try day.occurrenceDayKey >= today || context.taskIDsWithActiveWork().contains(dayTaskID)
        // A day that was skipped, or edited on its own page, stays what it is.
        let isUnedited = task.clientMutationID == dayTaskID
            || (task.title == template.title && task.notes == template.notes && task.estimatedSeconds == template.estimatedSeconds
                && task.dueAt == nil && task.remindAt == nil && task.startDayKey == nil && task.archivedAt == nil)
        let goal = try taskRepository.taskQuantityGoals(taskID: dayTaskID).first
        let templateGoal = try taskRepository.taskQuantityGoals(taskID: templateTaskID).first
        let entries = try context.fetch(FetchDescriptor<TaskQuantityEntry>(predicate: #Predicate { $0.taskID == dayTaskID }))
            .visibleDeduplicatedByID()
        guard isCurrent, isUnedited, day.skippedAt == nil,
              entries.isEmpty || (goal?.targetAmount == templateGoal?.targetAmount && goal?.unitLabel == templateGoal?.unitLabel)
        else { return }

        for entry in entries {
            entry.taskID = templateTaskID
            entry.quantityGoalID = TaskProgressIdentity.quantityGoalID(taskID: templateTaskID)
            entry.markMutated(at: now, deviceID: deviceID)
        }
        try reassign(#Predicate<TimeSegment> { $0.taskID == dayTaskID }) { $0.taskID = templateTaskID }
        try reassign(#Predicate<TimeSession> { $0.taskID == dayTaskID }) { $0.taskID = templateTaskID }
        try reassign(#Predicate<PomodoroRun> { $0.taskID == dayTaskID }) { $0.taskID = templateTaskID }
        try reassign(#Predicate<TaskNode> { $0.parentID == dayTaskID }) { $0.parentID = templateTaskID }
        try reassign(#Predicate<ChecklistItem> { $0.taskID == dayTaskID }) { $0.taskID = templateTaskID }
        try reassign(#Predicate<PageLine> { $0.taskID == dayTaskID }) { $0.taskID = templateTaskID }
        try reassign(#Predicate<PageLine> { $0.projectID == dayTaskID }) { $0.projectID = templateTaskID }
        try reassign(#Predicate<InboxItem> { $0.trackedTaskID == dayTaskID }) { $0.trackedTaskID = templateTaskID }
        // Pins and the heat map.
        try reassign(#Predicate<SyncedPreference> { $0.valueJSON.contains(dayTaskID.uuidString) }) {
            $0.valueJSON = $0.valueJSON.replacingOccurrences(of: dayTaskID.uuidString, with: templateTaskID.uuidString)
        }
        goal?.markDeleted(at: now, deviceID: deviceID)
        day.markDeleted(at: now, deviceID: deviceID)
        task.markDeleted(at: now, deviceID: deviceID)
    }

    private func reassign<Model: PersistentModel & SoftDeletablePersistentUUIDModel>(_ rows: Predicate<Model>, _ change: (Model) -> Void) throws {
        for row in try context.fetch(FetchDescriptor<Model>(predicate: rows)).visibleDeduplicatedByID() {
            change(row)
            row.markMutated(at: now, deviceID: deviceID)
        }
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

    /// `isStart` when the task just began to repeat: one that was done before
    /// has also done the day it starts on.
    private func generateToday(_ rule: TaskRecurrenceRule, templates: Templates, isStart: Bool) throws -> Set<StoreDomainEvent> {
        guard let schedule = TaskRecurrenceSchedule(rule: rule),
              templates.eligibleTaskIDs.contains(rule.templateTaskID),
              let template = templates.tasks.first(where: { $0.id == rule.templateTaskID })
        else {
            return []
        }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: schedule.timeZone)
        // A rule changed today does not bring back days before the change.
        let changedDayKey = min(TaskRecurrenceDayKey.value(for: rule.updatedAt, timeZone: schedule.timeZone), todayKey)
        let earliestDayKey = max(rule.startDayKey, changedDayKey, template.startDayKey ?? "")
        guard let dayKey = schedule.latestOccurrence(onOrBefore: todayKey),
              dayKey >= earliestDayKey,
              let startOfDay = TaskRecurrenceDayKey.date(from: dayKey, timeZone: schedule.timeZone)
        else {
            return []
        }
        let new = TaskRecurrenceOccurrence(
            ruleID: rule.id,
            templateTaskID: template.id,
            occurrenceDayKey: dayKey,
            timeZoneIdentifier: rule.timeZoneIdentifier,
            deviceID: deviceID
        )
        let taskID = new.generatedTaskID, occurrenceID = new.id
        let stored = try context.fetch(
            FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.id == occurrenceID })
        ).deduplicatedByID().first
        // A deleted task of that day leaves its tombstone, so it stays deleted.
        // Only a day that ended with the repeating comes back with it.
        let comesBack = isStart && stored?.deletedAt != nil
        guard templates.tasks.contains(where: { $0.id == taskID }) == false,
              try comesBack || (stored == nil && context.fetchCount(
                  FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == taskID })
              ) == 0)
        else {
            return []
        }

        if comesBack, let stored {
            stored.deletedAt = nil
            stored.skippedAt = nil
            stored.markMutated(at: now, deviceID: deviceID)
        } else {
            new.createdAt = startOfDay
            new.updatedAt = startOfDay
            new.clientMutationID = new.id
            context.insert(new)
        }
        let task = try SwiftDataTaskRepository(context: context, deviceID: deviceID).createGeneratedRecurrenceTask(
            id: taskID,
            template: template,
            occurrenceDayKey: dayKey,
            createdAt: startOfDay
        )
        if isStart, let completedAt = template.completedAt {
            task.completedAt = completedAt
            task.markMutated(at: now, deviceID: deviceID)
        }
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
        let goalID = TaskProgressIdentity.quantityGoalID(taskID: taskID)
        if let stored = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(predicate: #Predicate { $0.id == goalID })
        ).deduplicatedByID().first {
            stored.targetAmount = source.targetAmount
            stored.unitLabel = source.unitLabel
            stored.deletedAt = nil
            stored.markMutated(at: now, deviceID: deviceID)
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
