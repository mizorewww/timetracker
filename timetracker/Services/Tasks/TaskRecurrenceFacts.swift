import Foundation

/// The daily rules and days that have synced together with the tasks they
/// belong to. The others are left out, and their tasks are named as incomplete.
nonisolated struct TaskRecurrenceFacts {
    private(set) var rules: [TaskRecurrenceRule] = []
    private(set) var occurrences: [TaskRecurrenceOccurrence] = []
    private(set) var incompleteTemplateTaskIDs = Set<UUID>()
    private(set) var incompleteGeneratedTaskIDs = Set<UUID>()

    init() {}

    /// Expects visible rows, one per ID.
    init(taskIDs: Set<UUID>, rules: [TaskRecurrenceRule], occurrences: [TaskRecurrenceOccurrence]) {
        self.rules = rules.filter { taskIDs.contains($0.templateTaskID) }
        let templateByRuleID = Dictionary(uniqueKeysWithValues: self.rules.map { ($0.id, $0.templateTaskID) })
        for occurrence in occurrences {
            let hasGeneratedTask = taskIDs.contains(occurrence.generatedTaskID)
            if hasGeneratedTask, templateByRuleID[occurrence.ruleID] == occurrence.templateTaskID {
                self.occurrences.append(occurrence)
                continue
            }
            if taskIDs.contains(occurrence.templateTaskID) {
                incompleteTemplateTaskIDs.insert(occurrence.templateTaskID)
            }
            if hasGeneratedTask {
                incompleteGeneratedTaskIDs.insert(occurrence.generatedTaskID)
            }
        }
    }
}
