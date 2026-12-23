import Foundation

struct TaskStore {
    private(set) var tasks: [TaskNode] = []
    private(set) var categories: [TaskCategory] = []
    private(set) var categoryAssignments: [TaskCategoryAssignment] = []
    private(set) var recurrenceRules: [TaskRecurrenceRule] = []
    private(set) var recurrenceOccurrences: [TaskRecurrenceOccurrence] = []
    private(set) var quantityGoals: [TaskQuantityGoal] = []
    private(set) var quantityEntries: [TaskQuantityEntry] = []
    private(set) var incompleteRecurrenceTemplateTaskIDs = Set<UUID>()
    private(set) var incompleteRecurrenceGeneratedTaskIDs = Set<UUID>()
    private(set) var incompleteQuantityProgressTaskIDs = Set<UUID>()

    mutating func refresh(repository: SwiftDataTaskRepository) throws {
        tasks = try repository.allNodes()
        categories = try repository.categories()
        categoryAssignments = try repository.categoryAssignments()
        try refreshTaskProgress(repository: repository)
    }

    mutating func refreshTaskScoped(taskIDs: Set<UUID>, repository: SwiftDataTaskRepository) throws {
        guard taskIDs.isEmpty == false else { return }
        var fetchedTasks = try repository.tasks(ids: taskIDs)
        let visibleScopeIDs = Set(fetchedTasks.map(\.id))
        let cachedRelatedTaskIDs = Set(
            recurrenceOccurrences.lazy.filter {
                visibleScopeIDs.contains($0.templateTaskID) ||
                    visibleScopeIDs.contains($0.generatedTaskID)
            }.map(\.generatedTaskID)
        )
        let fetchedRelatedTaskIDs = try Set(
            repository.taskRecurrenceOccurrences(
                taskIDs: visibleScopeIDs
            ).map(\.generatedTaskID)
        )
        let relatedTaskIDs = cachedRelatedTaskIDs.union(
            fetchedRelatedTaskIDs
        )
        fetchedTasks = try (
            fetchedTasks + (repository.tasks(ids: relatedTaskIDs))
        ).deduplicatedByID()
        let scopedTaskIDs = taskIDs.union(relatedTaskIDs)

        // Tasks below one that is gone or has not synced stay, as in a full refresh.
        tasks = (tasks.filter { scopedTaskIDs.contains($0.id) == false } + fetchedTasks)
            .deduplicatedByID()
            .sorted(byKey: \.hierarchyOrderKey, by: <)
        categories = try repository.categories()
        categoryAssignments = try repository.categoryAssignments()
        try refreshTaskProgress(repository: repository)
    }

    /// Always everything. Records whose counterpart has not synced yet are
    /// left out of the arrays, so a part could not tell which are incomplete.
    private mutating func refreshTaskProgress(
        repository: SwiftDataTaskRepository
    ) throws {
        recurrenceRules = try repository.taskRecurrenceRules()
        recurrenceOccurrences = try repository.taskRecurrenceOccurrences()
        quantityGoals = try repository.taskQuantityGoals()
        quantityEntries = try repository.taskQuantityEntries()
        try hideIncompleteTaskProgressRelationships(
            deletedQuantityGoalIDs: repository.deletedTaskQuantityGoalIDs()
        )
    }

    private mutating func hideIncompleteTaskProgressRelationships(deletedQuantityGoalIDs: Set<UUID>) {
        incompleteRecurrenceTemplateTaskIDs = []
        incompleteRecurrenceGeneratedTaskIDs = []
        incompleteQuantityProgressTaskIDs = []
        let taskIDs = Set(tasks.map(\.id))
        let visibleRuleByID = recurrenceRules
            .filter { $0.deletedAt == nil }
            .latestByID()
        for occurrence in recurrenceOccurrences where
            occurrence.deletedAt == nil
        {
            let relationshipIsComplete =
                visibleRuleByID[occurrence.ruleID]?.templateTaskID ==
                occurrence.templateTaskID &&
                taskIDs.contains(occurrence.templateTaskID) &&
                taskIDs.contains(occurrence.generatedTaskID)
            guard relationshipIsComplete == false else { continue }
            if taskIDs.contains(occurrence.templateTaskID) {
                incompleteRecurrenceTemplateTaskIDs.insert(
                    occurrence.templateTaskID
                )
            }
            if taskIDs.contains(occurrence.generatedTaskID) {
                incompleteRecurrenceGeneratedTaskIDs.insert(
                    occurrence.generatedTaskID
                )
            }
        }
        recurrenceRules.removeAll {
            taskIDs.contains($0.templateTaskID) == false
        }
        let ruleByID = Dictionary(
            uniqueKeysWithValues: recurrenceRules.map { ($0.id, $0) }
        )
        recurrenceOccurrences.removeAll {
            ruleByID[$0.ruleID]?.templateTaskID != $0.templateTaskID ||
                taskIDs.contains($0.templateTaskID) == false ||
                taskIDs.contains($0.generatedTaskID) == false
        }
        quantityGoals.removeAll {
            taskIDs.contains($0.taskID) == false
        }
        let goalByID = Dictionary(
            uniqueKeysWithValues: quantityGoals.map { ($0.id, $0) }
        )
        // An amount recorded elsewhere can outlive its goal. Nothing is on its
        // way for it, so it is hidden without marking the task incomplete.
        for entry in quantityEntries where deletedQuantityGoalIDs.contains(entry.quantityGoalID) == false {
            let goal = goalByID[entry.quantityGoalID]
            guard taskIDs.contains(entry.taskID) == false ||
                goal?.taskID != entry.taskID
            else {
                continue
            }
            var participantIDs = Set<UUID>()
            if taskIDs.contains(entry.taskID) {
                participantIDs.insert(entry.taskID)
            }
            if let goal, taskIDs.contains(goal.taskID) {
                participantIDs.insert(goal.taskID)
            }
            incompleteQuantityProgressTaskIDs.formUnion(participantIDs)
        }
        quantityEntries.removeAll {
            taskIDs.contains($0.taskID) == false ||
                goalByID[$0.quantityGoalID]?.taskID != $0.taskID
        }
        recurrenceRules.sort { $0.id < $1.id }
        recurrenceOccurrences.sort { $0.id < $1.id }
        quantityGoals.sort { $0.id < $1.id }
        quantityEntries.sort {
            $0.recordedAt == $1.recordedAt
                ? $0.id < $1.id
                : $0.recordedAt < $1.recordedAt
        }
    }
}
