import Foundation
import SwiftData

/// What a task that stopped repeating took over from its last day, so undo
/// writes back exactly the same.
nonisolated struct EndedRecurrenceDay {
    let templateTaskID: UUID
    let dayTaskID: UUID
    let templateCompletedAt: Date?
    let dayCompletedAt: Date?
    var movedRows: [AnyKeyPath: Set<UUID>] = [:]
    var preferences: [UUID: (before: String, after: String)] = [:]
    var removedGoalID: UUID?
    /// Nil when the day stayed.
    var removedOccurrenceID: UUID?
}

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
    /// strictly dominating timestamp. Also returns the day that this ended.
    func save(_ draft: TaskRecurrenceDraft?, templateTaskID: UUID) throws -> (events: Set<StoreDomainEvent>, endedDay: EndedRecurrenceDay?) {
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
            guard let current else { return ([], nil) }
            let endedDay = current.isEnabled ? try endLastDay(of: templateTaskID) : nil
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
            return ([], endedDay)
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
        return try (generateToday(rule, templates: templates, isStart: startsRepeating), nil)
    }

    /// A task that stops repeating is as done as its last day was. Today's goes
    /// on as the task itself, so that no second one is left behind and every
    /// page shows the same: its records keep everything but the task they name.
    @discardableResult
    func endLastDay(of templateTaskID: UUID) throws -> EndedRecurrenceDay? {
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        guard let day = try taskRepository.recurrenceFacts().latestOccurrence(of: templateTaskID),
              let task = try taskRepository.task(id: day.generatedTaskID),
              let template = try taskRepository.task(id: templateTaskID)
        else { return nil }
        var ended = EndedRecurrenceDay(
            templateTaskID: templateTaskID, dayTaskID: task.id,
            templateCompletedAt: template.completedAt, dayCompletedAt: task.completedAt
        )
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
        let hasEntries = try context.fetch(FetchDescriptor<TaskQuantityEntry>()).visibleDeduplicatedByID().contains { $0.taskID == dayTaskID }
        guard isCurrent, isUnedited, day.skippedAt == nil,
              hasEntries == false || (goal?.targetAmount == templateGoal?.targetAmount && goal?.unitLabel == templateGoal?.unitLabel)
        else { return ended }

        ended.movedRows = try moveRecords(from: dayTaskID, to: templateTaskID)
        // Pins and the heat map.
        for preference in try context.fetch(FetchDescriptor<SyncedPreference>()).visibleDeduplicatedByID()
            where preference.valueJSON.contains(dayTaskID.uuidString)
        {
            let before = preference.valueJSON
            preference.valueJSON = before.replacingOccurrences(of: dayTaskID.uuidString, with: templateTaskID.uuidString)
            preference.markMutated(at: now, deviceID: deviceID)
            ended.preferences[preference.id] = (before, preference.valueJSON)
        }
        ended.removedGoalID = goal?.id
        ended.removedOccurrenceID = day.id
        goal?.markDeleted(at: now, deviceID: deviceID)
        day.markDeleted(at: now, deviceID: deviceID)
        task.markDeleted(at: now, deviceID: deviceID)
        return ended
    }

    /// Takes `endLastDay` back: the day gets back the rows it gave away, and
    /// what was changed or recorded since stays.
    func restoreLastDay(_ ended: EndedRecurrenceDay) throws {
        let (templateTaskID, dayTaskID) = (ended.templateTaskID, ended.dayTaskID)
        if let template = try SwiftDataTaskRepository(context: context, deviceID: deviceID).task(id: templateTaskID),
           template.completedAt == ended.dayCompletedAt, template.completedAt != ended.templateCompletedAt
        {
            template.completedAt = ended.templateCompletedAt
            template.markMutated(at: now, deviceID: deviceID)
        }
        guard let occurrenceID = ended.removedOccurrenceID else { return }
        try revive(#Predicate<TaskNode> { $0.id == dayTaskID })
        try revive(#Predicate<TaskRecurrenceOccurrence> { $0.id == occurrenceID })
        if let goalID = ended.removedGoalID { try revive(#Predicate<TaskQuantityGoal> { $0.id == goalID }) }
        _ = try moveRecords(from: templateTaskID, to: dayTaskID, only: ended.movedRows)
        for preference in try context.fetch(FetchDescriptor<SyncedPreference>()).visibleDeduplicatedByID() {
            guard let value = ended.preferences[preference.id], preference.valueJSON == value.after else { continue }
            preference.valueJSON = value.before
            preference.markMutated(at: now, deviceID: deviceID)
        }
    }

    private func revive<Row: PersistentModel & SoftDeletablePersistentUUIDModel>(_ rows: Predicate<Row>) throws {
        guard let row = try context.fetch(FetchDescriptor(predicate: rows)).deduplicatedByID().first, row.deletedAt != nil else { return }
        row.deletedAt = nil
        row.markMutated(at: now, deviceID: deviceID)
    }

    /// Everything that names one task names the other instead, or of that only
    /// `rows`. Returns the rows it changed, by field.
    private func moveRecords(
        from old: UUID, to new: UUID, only rows: [AnyKeyPath: Set<UUID>]? = nil
    ) throws -> [AnyKeyPath: Set<UUID>] {
        var moved: [AnyKeyPath: Set<UUID>] = [:]
        func move<Row: PersistentModel & SoftDeletablePersistentUUIDModel, ID: Equatable>(
            _ field: ReferenceWritableKeyPath<Row, ID>, _ old: ID, _ new: ID
        ) throws {
            for row in try context.fetch(FetchDescriptor<Row>()).visibleDeduplicatedByID()
                where row[keyPath: field] == old && (rows == nil || rows?[field]?.contains(row.id) == true)
            {
                row[keyPath: field] = new
                row.markMutated(at: now, deviceID: deviceID)
                moved[field, default: []].insert(row.id)
            }
        }
        try move(\TimeSegment.taskID, old, new)
        try move(\TimeSession.taskID, old, new)
        try move(\PomodoroRun.taskID, old, new)
        try move(\TaskNode.parentID, old, new)
        try move(\ChecklistItem.taskID, old, new)
        try move(\TaskQuantityEntry.taskID, old, new)
        try move(\TaskQuantityEntry.quantityGoalID, TaskProgressIdentity.quantityGoalID(taskID: old), TaskProgressIdentity.quantityGoalID(taskID: new))
        try move(\PageLine.taskID, old, new)
        try move(\PageLine.projectID, old, new)
        try move(\InboxItem.trackedTaskID, old, new)
        return moved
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
