import Foundation

/// The recurrence rules and occurrences that have synced together with the tasks
/// they belong to. The others are left out, and their tasks are named as
/// incomplete (unless the missing counterpart was intentionally soft-deleted).
nonisolated struct TaskRecurrenceFacts {
    private(set) var rules: [TaskRecurrenceRule] = []
    private(set) var occurrences: [TaskRecurrenceOccurrence] = []
    private(set) var incompleteTemplateTaskIDs = Set<UUID>()
    private(set) var incompleteGeneratedTaskIDs = Set<UUID>()
    private var occurrenceByTaskID: [UUID: TaskRecurrenceOccurrence] = [:]
    private var occurrencesByTemplateID: [UUID: [String: TaskRecurrenceOccurrence]] = [:]
    private var ruleByTemplateID: [UUID: TaskRecurrenceRule] = [:]
    private var startDayKeys: [UUID: String] = [:]
    /// Tasks of days that have not synced yet.
    private var unsyncedTaskIDs = Set<UUID>()

    init() {}

    /// Expects visible rows, one per ID.
    init(
        tasks: [TaskNode],
        deletedTaskIDs: Set<UUID> = [],
        rules: [TaskRecurrenceRule],
        occurrences: [TaskRecurrenceOccurrence]
    ) {
        let taskIDs = Set(tasks.map(\.id))
        startDayKeys = tasks.reduce(into: [:]) { $0[$1.id] = $1.startDayKey }
        self.rules = rules.filter { taskIDs.contains($0.templateTaskID) }
        let templateByRuleID = Dictionary(uniqueKeysWithValues: self.rules.map { ($0.id, $0.templateTaskID) })
        for occurrence in occurrences {
            let hasGeneratedTask = taskIDs.contains(occurrence.generatedTaskID)
            if hasGeneratedTask, templateByRuleID[occurrence.ruleID] == occurrence.templateTaskID {
                self.occurrences.append(occurrence)
                continue
            }
            if hasGeneratedTask == false, deletedTaskIDs.contains(occurrence.generatedTaskID) {
                continue
            }
            if taskIDs.contains(occurrence.templateTaskID) == false, deletedTaskIDs.contains(occurrence.templateTaskID) {
                continue
            }
            unsyncedTaskIDs.insert(occurrence.generatedTaskID)
            if taskIDs.contains(occurrence.templateTaskID) {
                incompleteTemplateTaskIDs.insert(occurrence.templateTaskID)
            }
            if hasGeneratedTask {
                incompleteGeneratedTaskIDs.insert(occurrence.generatedTaskID)
            }
        }
        ruleByTemplateID = self.rules.filter(\.isEnabled).reduce(into: [:]) { $0[$1.templateTaskID] = $1 }
        self.occurrences.forEach { index($0) }
    }

    private mutating func index(_ occurrence: TaskRecurrenceOccurrence) {
        occurrenceByTaskID[occurrence.generatedTaskID] = occurrence
        occurrencesByTemplateID[occurrence.templateTaskID, default: [:]][occurrence.occurrenceDayKey] = occurrence
    }

    /// With a day that was just generated.
    func adding(_ occurrence: TaskRecurrenceOccurrence) -> TaskRecurrenceFacts {
        var facts = self
        facts.occurrences.append(occurrence)
        facts.index(occurrence)
        return facts
    }

    /// The one rule for which task is meant where a repeating task, or the task
    /// it has on some day, is named. Everything that times, completes, counts
    /// or suggests a task asks here.
    ///
    /// - A line on the page of `dayKey` means the task of that day, and on a
    ///   day without one the repeating task. It never means another day.
    /// - Elsewhere it is the latest one, or, once it no longer repeats, the
    ///   repeating task itself.
    func workTaskID(for taskID: UUID, on dayKey: String? = nil) -> UUID {
        if let dayKey {
            return switch day(of: taskID, on: dayKey) {
            case let .task(id), let .refused(id, _): id
            case let .missing(rule): rule.templateTaskID
            }
        }
        let templateID = occurrenceByTaskID[taskID]?.templateTaskID ?? taskID
        guard isRepeating(templateID) else { return templateID }
        return latestOccurrence(of: templateID)?.generatedTaskID ?? taskID
    }

    /// What a repeating task, or any other, has on a day.
    enum Day {
        case task(UUID)
        /// The rule has this day, and nothing has generated its task yet.
        case missing(TaskRecurrenceRule)
        case refused(UUID, TaskTrackingObstacle)
    }

    /// The one rule for what is ticked, timed or counted on a day. It is never
    /// that of another day. What `isPlanned` on a day from before the task began
    /// to repeat is still to do there.
    func day(of taskID: UUID, on dayKey: String, isPlanned: Bool = false) -> Day {
        let named = occurrenceByTaskID[taskID], templateID = named?.templateTaskID ?? taskID
        func task(_ occurrence: TaskRecurrenceOccurrence) -> Day {
            occurrence.skippedAt == nil ? .task(occurrence.generatedTaskID) : .refused(occurrence.generatedTaskID, .skippedDay)
        }
        if let occurrence = occurrencesByTemplateID[templateID]?[dayKey] { return task(occurrence) }
        guard let rule = ruleByTemplateID[templateID] else {
            if incompleteTemplateTaskIDs.contains(taskID) { return .refused(taskID, .noTaskOnDay) }
            return named.map(task) ?? .task(taskID)
        }
        guard let schedule = TaskRecurrenceSchedule(rule: rule) else { return .refused(templateID, .noTaskOnDay) }
        let todayKey = TaskRecurrenceDayKey.value(for: Date(), timeZone: schedule.timeZone)
        let isUnsynced = unsyncedTaskIDs.contains(TaskProgressIdentity.generatedTaskID(ruleID: rule.id, dayKey: dayKey))
        guard let scheduled = schedule.latestOccurrence(onOrBefore: dayKey) else {
            return isPlanned && dayKey <= todayKey && isUnsynced == false ? .missing(rule) : .refused(templateID, .noTaskOnDay)
        }
        // Between two days of a weekly or monthly task, the one that is still due.
        if let named, named.occurrenceDayKey == scheduled { return task(named) }
        guard scheduled == dayKey, dayKey >= startDayKeys[templateID] ?? "", isUnsynced == false else { return .refused(templateID, .noTaskOnDay) }
        return dayKey > todayKey ? .refused(templateID, .futureDay) : .missing(rule)
    }

    /// The task of the skipped day that `taskID` has there. Nothing is planned on it before it is taken back.
    func skippedTaskID(for taskID: UUID, on dayKey: String) -> UUID? {
        if case let .refused(id, .skippedDay) = day(of: taskID, on: dayKey) { id } else { nil }
    }

    /// The task that a row of `taskID` acts on: a repeating one on its latest day.
    func actionTaskID(for taskID: UUID) -> UUID {
        isRepeating(taskID) ? workTaskID(for: taskID) : taskID
    }

    /// Whose timer that of `taskID` is: its own, or that of another day of the same repeating task, which
    /// may run past midnight. It is one task, with one timer.
    func runningTaskID(for taskID: UUID, among running: some Collection<UUID>) -> UUID? {
        running.contains(taskID) ? taskID : running.first { isSameTask($0, taskID) }
    }

    /// The one rule for which task a start of `taskID` times: of a repeating one that of today, unless another
    /// day still runs. `days` are those whose timer goes on when it was stopped moments ago.
    /// `onItsDay` is for a page of an earlier day, which means that day alone.
    func timerTarget(for taskID: UUID, onItsDay: Bool, running: some Collection<UUID>) -> (taskID: UUID, days: Set<UUID>) {
        let latest = workTaskID(for: taskID), repeating = repeatingTaskID(for: taskID)
        if onItsDay, taskID != latest, taskID != repeating { return (taskID, [taskID]) }
        let days = occurrencesByTemplateID[repeating].map { $0.values.map(\.generatedTaskID) } ?? []
        return (runningTaskID(for: latest, among: running) ?? latest, Set(days + [latest]))
    }

    /// Why the task cannot be ticked or timed: it repeats and its first day has
    /// not come, or it is a day that was skipped.
    func completionObstacle(of taskID: UUID) -> TaskTrackingObstacle? {
        if isRepeating(taskID) { return latestOccurrence(of: taskID) == nil ? .futureDay : .noTaskOnDay }
        return occurrenceByTaskID[taskID]?.skippedAt == nil ? nil : .skippedDay
    }

    /// While a task repeats, only the tasks of its days can be timed and completed.
    func isRepeating(_ taskID: UUID) -> Bool {
        ruleByTemplateID[taskID] != nil
    }

    func occurrence(ofTask taskID: UUID) -> TaskRecurrenceOccurrence? {
        occurrenceByTaskID[taskID]
    }

    func rule(ofRepeating taskID: UUID) -> TaskRecurrenceRule? {
        ruleByTemplateID[taskID]
    }

    /// The task and those of its other days, for one of them no later than that.
    func tasks(ofAllDaysUpTo taskID: UUID) -> [UUID] {
        let named = occurrenceByTaskID[taskID], templateID = named?.templateTaskID ?? taskID
        return [templateID] + (occurrencesByTemplateID[templateID] ?? [:]).values
            .filter { $0.occurrenceDayKey <= named?.occurrenceDayKey ?? $0.occurrenceDayKey }.map(\.generatedTaskID)
    }

    /// The task that repeats, of which the given one is a day, or the task itself.
    func repeatingTaskID(for taskID: UUID) -> UUID {
        occurrenceByTaskID[taskID]?.templateTaskID ?? taskID
    }

    /// A repeating task and its days are one.
    func isSameTask(_ taskID: UUID?, _ other: UUID?) -> Bool {
        taskID.map(repeatingTaskID) == other.map(repeatingTaskID)
    }

    func latestOccurrence(of templateTaskID: UUID) -> TaskRecurrenceOccurrence? {
        occurrencesByTemplateID[templateTaskID]?.max { $0.key < $1.key }?.value
    }
}
