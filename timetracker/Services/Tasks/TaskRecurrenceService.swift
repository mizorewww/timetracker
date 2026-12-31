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
    /// active rule, provided it is not earlier than `startDayKey`. After a
    /// change, `previous` is what `currentDays` was before it.
    func generateToday(after previous: [UUID: String]? = nil) throws -> Set<StoreDomainEvent> {
        try withActiveRules(or: []) { rules, templates in
            try rules.reduce(into: []) { events, rule in
                let isNew = previous.map { $0[rule.id] != currentDay(of: rule, templates: templates) } ?? false
                try events.formUnion(generateToday(rule, templates: templates, isNew: isNew))
            }
        }
    }

    /// The day that each active rule is on.
    func currentDays() throws -> [UUID: String] {
        try withActiveRules(or: [:]) { rules, templates in
            rules.reduce(into: [:]) { $0[$1.id] = currentDay(of: $1, templates: templates) }
        }
    }

    private func withActiveRules<Result>(or none: Result, _ body: ([TaskRecurrenceRule], Templates) throws -> Result) throws -> Result {
        let rules = try context.fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
            .filter(\.isEnabled)
        return try rules.isEmpty ? none : body(rules, Templates(context: context))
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
        let previousDay = startsRepeating ? nil : current.flatMap { currentDay(of: $0, templates: templates) }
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
        let isNew = currentDay(of: rule, templates: templates) != previousDay
        return try (generateToday(rule, templates: templates, isNew: isNew, isStart: startsRepeating), nil)
    }

    /// A task that stops repeating is as done as its last day was. Today's goes
    /// on as the task itself, so that no second one is left behind and every
    /// page shows the same: its records keep everything but the task they name.
    @discardableResult
    func endLastDay(of templateTaskID: UUID) throws -> EndedRecurrenceDay? {
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let recurrence = try taskRepository.recurrenceFacts()
        guard let day = recurrence.latestOccurrence(of: templateTaskID),
              let task = try taskRepository.task(id: day.generatedTaskID),
              let template = try taskRepository.task(id: templateTaskID)
        else { return nil }
        var ended = EndedRecurrenceDay(
            templateTaskID: templateTaskID, dayTaskID: task.id,
            templateCompletedAt: template.completedAt, dayCompletedAt: task.completedAt
        )
        let dayTaskID = task.id
        let timeZone = TimeZone(identifier: day.timeZoneIdentifier) ?? .current
        let days = recurrence.occurrences.filter { $0.templateTaskID == templateTaskID }
        let activeTaskIDs = try context.taskIDsWithActiveWork().intersection(days.map(\.generatedTaskID))
        let today = TaskRecurrenceDayKey.value(for: now, timeZone: timeZone)
        let goal = try taskRepository.taskQuantityGoals(taskID: dayTaskID).first
        let templateGoal = try taskRepository.taskQuantityGoals(taskID: templateTaskID).first
        let hasEntries = try context.fetch(FetchDescriptor<TaskQuantityEntry>()).visibleDeduplicatedByID().contains { $0.taskID == dayTaskID }
        let goesOn = (day.occurrenceDayKey >= today || activeTaskIDs.contains(dayTaskID)) && Self.isUnedited(task, from: template)
            && (hasEntries == false || (goal?.targetAmount == templateGoal?.targetAmount && goal?.unitLabel == templateGoal?.unitLabel))
        // What runs must be the task that every page then shows.
        if let running = days.first(where: { activeTaskIDs.contains($0.generatedTaskID) && (goesOn && $0.generatedTaskID == dayTaskID) == false }) {
            throw TaskRecurrenceMutationError.dayHasActiveWork(dayKey: running.occurrenceDayKey)
        }

        // Done before this one day, and not taken up on it, it is still done.
        let doneDay = template.completedAt.map { TaskRecurrenceDayKey.value(for: $0, timeZone: timeZone) } ?? today
        let isStillDone = try task.isCompleted == false && days.count { $0.occurrenceDayKey > doneDay } == 1 && isUsed(dayTaskID) == false
        if template.completedAt != task.completedAt, isStillDone == false {
            template.completedAt = task.completedAt
            template.markMutated(at: now, deviceID: deviceID)
        }
        guard goesOn else { return ended }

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

    /// A day that was edited on its own page stays what it is. One that is again as it was generated counts as never edited.
    static func isUnedited(_ day: TaskNode, from template: TaskNode) -> Bool {
        day.clientMutationID == day.id
            || (day.title == template.title && day.notes == template.notes && day.estimatedSeconds == template.estimatedSeconds
                && day.dueAt == nil && day.remindAt == nil && day.startDayKey == nil && day.archivedAt == nil)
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
        // What runs goes with it: an undone stop runs on in a record of its own.
        var rows = ended.movedRows
        let time = SwiftDataTimeTrackingRepository(context: context)
        for segment in try time.activeSegments() where segment.taskID == templateTaskID {
            rows[\TimeSegment.taskID, default: []].insert(segment.id)
            rows[\TimeSession.taskID, default: []].insert(segment.sessionID)
        }
        for run in try SwiftDataPomodoroRepository(context: context, timeRepository: time).activeRuns() where run.taskID == templateTaskID {
            rows[\PomodoroRun.taskID, default: []].insert(run.id)
        }
        _ = try moveRecords(from: templateTaskID, to: dayTaskID, only: rows)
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

    /// Skips a day of a repeating task, or takes that back. A day that is done, or that no longer repeats,
    /// is not skipped. `taskID` names the day itself, or the task that repeats with `dayKey`: a day that
    /// nothing has generated yet is generated then, and undoing the skip `removesDay` again.
    @discardableResult
    func setOccurrenceSkipped(
        taskID: UUID, on dayKey: String? = nil, isSkipped: Bool, at date: Date? = nil, removesDay: Bool = false
    ) throws -> (isChanged: Bool, isNewDay: Bool) {
        let tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let recurrence = try tasks.recurrenceFacts()
        var target = recurrence.occurrence(ofTask: dayKey.map { recurrence.workTaskID(for: taskID, on: $0) } ?? taskID)
        var isNewDay = false
        if target == nil, isSkipped, let dayKey, case let .missing(rule) = recurrence.day(of: taskID, on: dayKey, isPlanned: true) {
            target = try generateDay(rule, on: dayKey).day
            isNewDay = true
        }
        guard let target, let task = try tasks.task(id: target.generatedTaskID) else { throw TaskRecurrenceMutationError.occurrenceCannotSkip }
        if isSkipped, target.skippedAt == nil {
            guard task.isCompleted == false else { throw TaskRecurrenceMutationError.doneCannotSkip }
            guard recurrence.isRepeating(target.templateTaskID) else { throw TaskRecurrenceMutationError.occurrenceCannotSkip }
        }
        let skippedAt = isSkipped ? date ?? target.skippedAt ?? now : nil
        guard target.skippedAt != skippedAt else { return (false, isNewDay) }
        target.skippedAt = skippedAt
        target.markMutated(at: now, deviceID: deviceID)
        if removesDay { try removeDays([target.id]) }
        return (true, isNewDay)
    }

    private struct Templates {
        let taskByID: [UUID: TaskNode]
        /// Tasks that can be repeated: available, and not generated themselves.
        let eligibleTaskIDs: Set<UUID>

        init(context: ModelContext) throws {
            let tasks = try SwiftDataTaskRepository(context: context).allNodes()
            taskByID = tasks.latestByID()
            eligibleTaskIDs = try TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)
                .subtracting(context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>()).map(\.generatedTaskID))
        }
    }

    /// The latest day of the rule up to today, unless that is from before the
    /// task or the rule was as it is.
    private func currentDay(of rule: TaskRecurrenceRule, templates: Templates) -> String? {
        guard let schedule = TaskRecurrenceSchedule(rule: rule),
              templates.eligibleTaskIDs.contains(rule.templateTaskID),
              let template = templates.taskByID[rule.templateTaskID]
        else {
            return nil
        }
        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: schedule.timeZone)
        // A rule changed today does not bring back days before the change.
        let changedDayKey = min(TaskRecurrenceDayKey.value(for: rule.updatedAt, timeZone: schedule.timeZone), todayKey)
        let earliestDayKey = max(rule.startDayKey, changedDayKey, template.startDayKey ?? "")
        return schedule.latestOccurrence(onOrBefore: todayKey).flatMap { $0 >= earliestDayKey ? $0 : nil }
    }

    /// `isNew` when the rule was not on this day until now, and `isStart` when
    /// the task just began to repeat: one that was done on that day has done it.
    private func generateToday(
        _ rule: TaskRecurrenceRule, templates: Templates, isNew: Bool, isStart: Bool = false
    ) throws -> Set<StoreDomainEvent> {
        guard let dayKey = currentDay(of: rule, templates: templates), let template = templates.taskByID[rule.templateTaskID] else { return [] }
        let taskID = TaskProgressIdentity.generatedTaskID(ruleID: rule.id, dayKey: dayKey)
        let stored = try storedOccurrence(rule, on: dayKey)
        // A deleted task of that day leaves its tombstone, so it stays deleted.
        // Only a day that ended, or was undone, with the rule comes back with it.
        let comesBack = isNew && stored?.deletedAt != nil
        guard templates.taskByID[taskID] == nil,
              try comesBack || (stored == nil && context.fetchCount(
                  FetchDescriptor<TaskNode>(predicate: #Predicate { $0.id == taskID })
              ) == 0)
        else {
            return []
        }
        let task = try insertDay(dayKey, of: rule, template: template).task
        if isStart, let completedAt = template.completedAt,
           TaskRecurrenceDayKey.value(for: completedAt, timeZone: TimeZone(identifier: rule.timeZoneIdentifier) ?? .current) == dayKey
        {
            task.completedAt = completedAt
            task.markMutated(at: now, deviceID: deviceID)
        }
        return [.tasksChanged]
    }

    /// The task of a day that `TaskRecurrenceFacts.day` calls missing. Asked for,
    /// one that was deleted or undone comes back.
    func generateDay(_ rule: TaskRecurrenceRule, on dayKey: String) throws -> (task: TaskNode, day: TaskRecurrenceOccurrence) {
        guard let template = try SwiftDataTaskRepository(context: context, deviceID: deviceID).task(id: rule.templateTaskID)
        else { throw TimeTrackingRepositoryError.taskUnavailable(.noTaskOnDay) }
        return try insertDay(dayKey, of: rule, template: template)
    }

    /// `recurrence` with the day that a line of `taskID` is on.
    func generatingDay(of taskID: UUID, on dayKey: String, in recurrence: TaskRecurrenceFacts) throws -> TaskRecurrenceFacts {
        switch recurrence.day(of: taskID, on: dayKey, isPlanned: true) {
        case .task: recurrence
        case let .missing(rule):
            try recurrence.adding(generateDay(rule, on: dayKey).day)
        case let .refused(_, obstacle): throw TimeTrackingRepositoryError.taskUnavailable(obstacle)
        }
    }

    /// The days that this transaction generated, for its undo.
    var generatedDays: Set<UUID> {
        Set((context.insertedModelsArray + context.changedModelsArray).compactMap { $0 as? TaskRecurrenceOccurrence }.filter { $0.deletedAt == nil && $0.skippedAt == nil }.map(\.id))
    }

    /// Takes back days that a command generated, unless they are used by now.
    func removeDays(_ ids: Set<UUID>) throws {
        guard ids.isEmpty == false else { return }
        for day in try context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>()).visibleDeduplicatedByID() where ids.contains(day.id) && day.skippedAt == nil {
            let tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID), taskID = day.generatedTaskID
            guard let task = try tasks.task(id: taskID), task.isCompleted == false, try isUsed(taskID) == false else { continue }
            for goal in try tasks.taskQuantityGoals(taskID: taskID) { goal.markDeleted(at: now, deviceID: deviceID) }
            task.markDeleted(at: now, deviceID: deviceID)
            day.markDeleted(at: now, deviceID: deviceID)
        }
    }

    private func isUsed(_ taskID: UUID) throws -> Bool {
        try context.fetch(FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.taskID == taskID })).visibleDeduplicatedByID().isEmpty == false
            || context.fetch(FetchDescriptor<TaskQuantityEntry>(predicate: #Predicate { $0.taskID == taskID })).visibleDeduplicatedByID().isEmpty == false
            || context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.taskID == taskID })).visibleDeduplicatedByID().isEmpty == false
            || context.fetch(FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })).visibleDeduplicatedByID().isEmpty == false
            || context.fetch(FetchDescriptor<TaskNode>(predicate: #Predicate { $0.parentID == taskID })).visibleDeduplicatedByID().isEmpty == false
    }

    private func storedOccurrence(_ rule: TaskRecurrenceRule, on dayKey: String) throws -> TaskRecurrenceOccurrence? {
        let id = TaskProgressIdentity.recurrenceOccurrenceID(ruleID: rule.id, dayKey: dayKey)
        return try context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.id == id })).deduplicatedByID().first
    }

    /// Rows that every device writes the same: identities and dates come from
    /// the rule and the day. What is there already is used.
    private func insertDay(
        _ dayKey: String, of rule: TaskRecurrenceRule, template: TaskNode
    ) throws -> (task: TaskNode, day: TaskRecurrenceOccurrence) {
        guard let startOfDay = TaskRecurrenceDayKey.date(from: dayKey, timeZone: TimeZone(identifier: rule.timeZoneIdentifier) ?? .current)
        else { throw TimeTrackingRepositoryError.taskUnavailable(.noTaskOnDay) }
        let tasks = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let taskID = TaskProgressIdentity.generatedTaskID(ruleID: rule.id, dayKey: dayKey), live = try tasks.task(id: taskID)
        let day: TaskRecurrenceOccurrence
        if let stored = try storedOccurrence(rule, on: dayKey) {
            day = stored
            if stored.deletedAt != nil || live == nil {
                stored.deletedAt = nil
                stored.skippedAt = nil
                stored.markMutated(at: now, deviceID: deviceID)
            }
        } else {
            day = TaskRecurrenceOccurrence(
                ruleID: rule.id, templateTaskID: template.id, occurrenceDayKey: dayKey, timeZoneIdentifier: rule.timeZoneIdentifier, deviceID: deviceID
            )
            day.createdAt = startOfDay
            day.updatedAt = startOfDay
            day.clientMutationID = day.id
            context.insert(day)
        }
        if let live { return (live, day) }
        let task = try tasks.createGeneratedRecurrenceTask(id: taskID, template: template, occurrenceDayKey: dayKey, createdAt: startOfDay)
        try copyQuantityGoal(from: template.id, to: taskID, createdAt: startOfDay)
        return (task, day)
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
