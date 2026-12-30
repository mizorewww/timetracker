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
    private var repeatingTaskIDs = Set<UUID>()

    init() {}

    /// Expects visible rows, one per ID.
    init(
        taskIDs: Set<UUID>,
        deletedTaskIDs: Set<UUID> = [],
        rules: [TaskRecurrenceRule],
        occurrences: [TaskRecurrenceOccurrence]
    ) {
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
            if taskIDs.contains(occurrence.templateTaskID) {
                incompleteTemplateTaskIDs.insert(occurrence.templateTaskID)
            }
            if hasGeneratedTask {
                incompleteGeneratedTaskIDs.insert(occurrence.generatedTaskID)
            }
        }
        repeatingTaskIDs = Set(self.rules.filter(\.isEnabled).map(\.templateTaskID))
        for occurrence in self.occurrences {
            occurrenceByTaskID[occurrence.generatedTaskID] = occurrence
            occurrencesByTemplateID[occurrence.templateTaskID, default: [:]][occurrence.occurrenceDayKey] = occurrence
        }
    }

    /// The one rule for which task is meant where a repeating task, or the task
    /// it has on some day, is named. Everything that times, completes, counts
    /// or suggests a task asks here.
    ///
    /// - A line on the page of `dayKey` means the task of that day. On a day
    ///   without one it means the task it names.
    /// - Elsewhere it is the latest one, or, once it no longer repeats, the
    ///   repeating task itself.
    func workTaskID(for taskID: UUID, on dayKey: String? = nil) -> UUID {
        let templateID = occurrenceByTaskID[taskID]?.templateTaskID ?? taskID
        if let dayKey { return occurrencesByTemplateID[templateID]?[dayKey]?.generatedTaskID ?? taskID }
        guard isRepeating(templateID) else { return templateID }
        return latestOccurrence(of: templateID)?.generatedTaskID ?? taskID
    }

    /// The task that a row of `taskID` acts on: a repeating one on its latest day.
    func actionTaskID(for taskID: UUID) -> UUID {
        isRepeating(taskID) ? workTaskID(for: taskID) : taskID
    }

    /// While a task repeats, only the tasks of its days can be timed and completed.
    func isRepeating(_ taskID: UUID) -> Bool {
        repeatingTaskIDs.contains(taskID)
    }

    func occurrence(ofTask taskID: UUID) -> TaskRecurrenceOccurrence? {
        occurrenceByTaskID[taskID]
    }

    /// The task that repeats, of which the given one is a day, or the task itself.
    func repeatingTaskID(for taskID: UUID) -> UUID {
        occurrenceByTaskID[taskID]?.templateTaskID ?? taskID
    }

    func latestOccurrence(of templateTaskID: UUID) -> TaskRecurrenceOccurrence? {
        occurrencesByTemplateID[templateTaskID]?.max { $0.key < $1.key }?.value
    }
}
