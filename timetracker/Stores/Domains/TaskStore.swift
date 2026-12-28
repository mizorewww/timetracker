import Foundation

/// Records whose counterpart has not synced yet are left out of the arrays.
struct TaskStore {
    private(set) var tasks: [TaskNode] = []
    private(set) var categories: [TaskCategory] = []
    private(set) var categoryAssignments: [TaskCategoryAssignment] = []
    private(set) var recurrence = TaskRecurrenceFacts()
    private(set) var quantityGoals: [TaskQuantityGoal] = []
    private(set) var quantityEntries: [TaskQuantityEntry] = []
    private(set) var incompleteQuantityProgressTaskIDs = Set<UUID>()

    mutating func refresh(repository: SwiftDataTaskRepository) throws {
        tasks = try repository.allNodes()
        categories = try repository.categories()
        categoryAssignments = try repository.categoryAssignments()
        let taskIDs = Set(tasks.map(\.id))
        recurrence = try TaskRecurrenceFacts(
            taskIDs: taskIDs,
            deletedTaskIDs: repository.deletedTaskIDs(),
            rules: repository.taskRecurrenceRules(),
            occurrences: repository.taskRecurrenceOccurrences()
        )

        quantityGoals = try repository.taskQuantityGoals().filter { taskIDs.contains($0.taskID) }
        let goalIDs = Set(quantityGoals.map(\.id))
        // An amount recorded elsewhere can outlive its goal. Nothing is on its
        // way for it, so it is hidden without marking the task incomplete.
        let settledGoalIDs = try goalIDs.union(repository.deletedTaskQuantityGoalIDs())
        let entries = try repository.taskQuantityEntries().filter { taskIDs.contains($0.taskID) }
        quantityEntries = entries.filter { goalIDs.contains($0.quantityGoalID) }
        incompleteQuantityProgressTaskIDs = Set(
            entries.filter { settledGoalIDs.contains($0.quantityGoalID) == false }.map(\.taskID)
        )
    }
}
