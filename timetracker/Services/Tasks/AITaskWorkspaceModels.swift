import Foundation
import SwiftData

/// `Values` are the fields the model may set. A tool call decodes into them.
nonisolated struct AITaskWorkspaceCategory: Encodable, Equatable, Identifiable, Sendable {
    struct Values: Decodable {
        var title: String
        var iconName: String
        var colorHex: String
        var includesInForecast: Bool
    }

    let id: UUID
    var title: String
    var iconName: String
    var colorHex: String
    var includesInForecast: Bool
    var sortOrder: Double
}

nonisolated struct AITaskWorkspaceTask: Encodable, Equatable, Identifiable, Sendable {
    struct Values: Decodable {
        var title: String
        var parentID: UUID?
        var categoryID: UUID?
        var notes: String
        var estimatedMinutes: Int?
        var dueAt: Date?
        var iconName: String
        var colorHex: String
        var quantityGoal: TaskQuantityGoalDraft?
        var dailyRecurrence: TaskDailyRecurrenceDraft?
    }

    let id: UUID
    var title: String
    var parentID: UUID?
    var categoryID: UUID?
    /// Set by the snapshot from the titles of the ancestors.
    var path = ""
    var notes: String
    var estimatedMinutes: Int?
    var dueAt: Date?
    var iconName: String
    var colorHex: String
    var sortOrder: Double
    var isArchived: Bool
    var quantityGoal: TaskQuantityGoalDraft?
    /// Whether amounts are recorded, which fixes the unit of the goal.
    var hasQuantityProgress = false
    /// Whether a daily task generated it, which keeps it from repeating itself.
    var isDailyOccurrence = false
    var dailyRecurrence: TaskDailyRecurrenceDraft?
}

nonisolated struct AITaskWorkspaceChecklistItem: Encodable, Equatable, Identifiable, Sendable {
    struct Values: Decodable {
        var title: String
        var isCompleted: Bool
        var iconName: String
        var colorHex: String
    }

    let id: UUID
    let taskID: UUID
    var title: String
    var isCompleted: Bool
    var iconName: String
    var colorHex: String
    var sortOrder: Double
}

nonisolated extension AITaskWorkspaceCategory {
    init(id: UUID, values: Values, sortOrder: Double) {
        self.init(
            id: id,
            title: values.title,
            iconName: values.iconName,
            colorHex: values.colorHex,
            includesInForecast: values.includesInForecast,
            sortOrder: sortOrder
        )
    }
}

nonisolated extension AITaskWorkspaceTask {
    init(id: UUID, values: Values, sortOrder: Double) {
        self.init(
            id: id,
            title: values.title,
            parentID: values.parentID,
            categoryID: values.categoryID,
            notes: values.notes,
            estimatedMinutes: values.estimatedMinutes,
            dueAt: values.dueAt,
            iconName: values.iconName,
            colorHex: values.colorHex,
            sortOrder: sortOrder,
            isArchived: false,
            quantityGoal: values.quantityGoal,
            dailyRecurrence: values.dailyRecurrence
        )
    }
}

nonisolated extension AITaskWorkspaceChecklistItem {
    init(id: UUID, taskID: UUID, values: Values, sortOrder: Double) {
        self.init(
            id: id,
            taskID: taskID,
            title: values.title,
            isCompleted: values.isCompleted,
            iconName: values.iconName,
            colorHex: values.colorHex,
            sortOrder: sortOrder
        )
    }
}

/// Every category, task and checklist item, as the model sees them. Always in
/// the same order, so two snapshots of the same data are equal.
nonisolated struct AITaskWorkspaceSnapshot: Encodable, Equatable, Sendable {
    let categories: [AITaskWorkspaceCategory]
    let tasks: [AITaskWorkspaceTask]
    let checklistItems: [AITaskWorkspaceChecklistItem]

    init(
        categories: [AITaskWorkspaceCategory],
        tasks: [AITaskWorkspaceTask],
        checklistItems: [AITaskWorkspaceChecklistItem]
    ) {
        self.categories = categories.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
        let paths = Self.paths(of: tasks)
        self.tasks = tasks.map { task in
            var task = task
            task.path = paths[task.id] ?? task.title
            return task
        }
        .sorted { ($0.path, $0.sortOrder, $0.id) < ($1.path, $1.sortOrder, $1.id) }
        self.checklistItems = checklistItems.sorted {
            ($0.taskID, $0.sortOrder, $0.id) < ($1.taskID, $1.sortOrder, $1.id)
        }
    }

    /// Whether a plan made from `baseline` still fits. The icon of a checklist
    /// item it leaves alone may have been suggested meanwhile.
    func matches(_ baseline: Self, changingItems itemIDs: Set<UUID>) -> Bool {
        func compared(_ items: [AITaskWorkspaceChecklistItem]) -> [AITaskWorkspaceChecklistItem] {
            items.map { item in
                guard itemIDs.contains(item.id) == false else { return item }
                var item = item
                (item.iconName, item.colorHex) = ("", "")
                return item
            }
        }
        return categories == baseline.categories && tasks == baseline.tasks
            && compared(checklistItems) == compared(baseline.checklistItems)
    }

    /// "Grandparent / Parent / Task" for each task. Synced data may hold a cycle.
    private static func paths(of tasks: [AITaskWorkspaceTask]) -> [UUID: String] {
        let taskByID = tasks.reduce(into: [UUID: AITaskWorkspaceTask]()) { $0[$1.id] = $1 }
        return taskByID.mapValues { task in
            var titles: [String] = []
            var visited = Set<UUID>()
            var next: AITaskWorkspaceTask? = task
            while let current = next, visited.insert(current.id).inserted {
                titles.append(current.title)
                next = current.parentID.flatMap { taskByID[$0] }
            }
            return titles.reversed().joined(separator: " / ")
        }
    }
}

nonisolated extension AITaskWorkspaceSnapshot {
    /// Reads every visible category, task and checklist item in the store.
    init(context: ModelContext) throws {
        let categories = try context.fetch(FetchDescriptor<TaskCategory>()).visibleDeduplicatedByID()
        let categoryIDs = Set(categories.map(\.id))
        let tasks = try context.fetch(FetchDescriptor<TaskNode>()).visibleDeduplicatedByID()
        let taskIDs = Set(tasks.map(\.id))
        let rootTaskIDs = TaskHierarchyRepairPlan(canonicalTasks: tasks).taskIDsToDisplayAsRoots
        let categoryAssignments = try context.fetch(FetchDescriptor<TaskCategoryAssignment>())
            .deduplicatedByID()
            .logicalWinners(by: \.taskID)
        let quantityGoals = try context.fetch(FetchDescriptor<TaskQuantityGoal>())
            .visibleDeduplicatedByID()
            .reduce(into: [:]) { $0[$1.taskID] = TaskQuantityGoalDraft(goal: $1) }
        let taskIDsWithProgress = try Set(context.fetch(FetchDescriptor<TaskQuantityEntry>())
            .visibleDeduplicatedByID()
            .map(\.taskID))
        let occurrenceTaskIDs = try Set(context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>()).map(\.generatedTaskID))
        let recurrenceRules = try context.fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
            .reduce(into: [:]) { $0[$1.templateTaskID] = TaskDailyRecurrenceDraft(rule: $1) }
        let checklistVisuals = try context.fetch(FetchDescriptor<ChecklistItemVisual>())
            .deduplicatedByID()
            .logicalWinners(by: \.checklistItemID)
            .filter { $0.value.deletedAt == nil }
        let checklistItems = try context.fetch(FetchDescriptor<ChecklistItem>())
            .visibleDeduplicatedByID()
            .filter { taskIDs.contains($0.taskID) }

        self.init(
            categories: categories.map { category in
                AITaskWorkspaceCategory(
                    id: category.id,
                    title: category.title,
                    iconName: ChecklistVisualSanitizer.sanitizedIcon(category.iconName),
                    colorHex: ChecklistVisualSanitizer.sanitizedColor(category.colorHex),
                    includesInForecast: category.includesInForecast,
                    sortOrder: category.sortOrder
                )
            },
            tasks: tasks.map { task in
                let parentID = rootTaskIDs.contains(task.id) ? nil : task.parentID
                let assignment = parentID == nil ? categoryAssignments[task.id] : nil
                return AITaskWorkspaceTask(
                    id: task.id,
                    title: task.title,
                    parentID: parentID,
                    categoryID: assignment.flatMap {
                        $0.deletedAt == nil && categoryIDs.contains($0.categoryID) ? $0.categoryID : nil
                    },
                    notes: task.notes ?? "",
                    estimatedMinutes: TaskEstimatePolicy.normalized(seconds: task.estimatedSeconds).map { $0 / 60 },
                    // Whole seconds, as in the JSON the model answers with.
                    dueAt: task.dueAt.map {
                        Date(timeIntervalSinceReferenceDate: $0.timeIntervalSinceReferenceDate.rounded(.down))
                    },
                    iconName: ChecklistVisualSanitizer.sanitizedIcon(task.iconName),
                    colorHex: ChecklistVisualSanitizer.sanitizedColor(task.colorHex),
                    sortOrder: task.sortOrder,
                    isArchived: task.isArchivedForLifecycle,
                    quantityGoal: quantityGoals[task.id],
                    hasQuantityProgress: taskIDsWithProgress.contains(task.id),
                    isDailyOccurrence: occurrenceTaskIDs.contains(task.id),
                    dailyRecurrence: recurrenceRules[task.id]
                )
            },
            checklistItems: checklistItems.map { item in
                AITaskWorkspaceChecklistItem(
                    id: item.id,
                    taskID: item.taskID,
                    title: item.title,
                    isCompleted: item.isCompleted,
                    iconName: ChecklistVisualSanitizer.sanitizedIcon(checklistVisuals[item.id]?.iconName),
                    colorHex: ChecklistVisualSanitizer.sanitizedColor(checklistVisuals[item.id]?.colorHex),
                    sortOrder: item.sortOrder
                )
            }
        )
    }
}
