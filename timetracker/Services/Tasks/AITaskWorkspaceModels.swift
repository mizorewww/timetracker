import Foundation
import SwiftData

nonisolated struct AITaskWorkspaceCategory:
    Codable,
    Equatable,
    Identifiable,
    Sendable
{
    let id: UUID
    var title: String
    var iconName: String
    var colorHex: String
    var includesInForecast: Bool
    var sortOrder: Double
}

nonisolated struct AITaskWorkspaceTask:
    Codable,
    Equatable,
    Identifiable,
    Sendable
{
    let id: UUID
    var title: String
    var parentID: UUID?
    var categoryID: UUID?
    var path: String
    var notes: String
    var estimatedMinutes: Int?
    var dueAt: Date?
    var iconName: String
    var colorHex: String
    var sortOrder: Double
    var isArchived: Bool
    var quantityGoal: TaskQuantityGoalDraft? = nil
    var dailyRecurrence: TaskDailyRecurrenceDraft? = nil
}

nonisolated struct AITaskWorkspaceChecklistItem:
    Codable,
    Equatable,
    Identifiable,
    Sendable
{
    let id: UUID
    let taskID: UUID
    var title: String
    var isCompleted: Bool
    var iconName: String
    var colorHex: String
    var sortOrder: Double
}

/// The complete, provider-facing task workspace. Arrays are canonically sorted
/// and task paths are always rebuilt from every available ancestor. No item
/// count or path-depth window is applied here.
nonisolated struct AITaskWorkspaceSnapshot: Encodable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let categories: [AITaskWorkspaceCategory]
    let tasks: [AITaskWorkspaceTask]
    let checklistItems: [AITaskWorkspaceChecklistItem]

    init(
        schemaVersion: Int = currentSchemaVersion,
        categories: [AITaskWorkspaceCategory],
        tasks: [AITaskWorkspaceTask],
        checklistItems: [AITaskWorkspaceChecklistItem]
    ) {
        self.schemaVersion = schemaVersion
        self.categories = Self.canonicalCategories(categories)
        self.tasks = Self.canonicalTasks(tasks)
        self.checklistItems = Self.canonicalChecklistItems(
            checklistItems,
            tasks: self.tasks
        )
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
            .logicalWinnersByTaskID()
        let quantityGoals = try context.fetch(FetchDescriptor<TaskQuantityGoal>())
            .visibleDeduplicatedByID()
            .reduce(into: [:]) { $0[$1.taskID] = TaskQuantityGoalDraft(goal: $1) }
        let recurrenceRules = try context.fetch(FetchDescriptor<TaskRecurrenceRule>())
            .visibleDeduplicatedByID()
            .reduce(into: [:]) { $0[$1.templateTaskID] = TaskDailyRecurrenceDraft(rule: $1) }
        let checklistVisuals = try context.fetch(FetchDescriptor<ChecklistItemVisual>())
            .deduplicatedByID()
            .logicalWinnersByChecklistItemID()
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
                    path: task.title,
                    notes: task.notes ?? "",
                    estimatedMinutes: TaskEstimatePolicy.normalized(seconds: task.estimatedSeconds).map { $0 / 60 },
                    dueAt: task.dueAt,
                    iconName: ChecklistVisualSanitizer.sanitizedIcon(task.iconName),
                    colorHex: ChecklistVisualSanitizer.sanitizedColor(task.colorHex),
                    sortOrder: task.sortOrder,
                    isArchived: task.isArchivedForLifecycle,
                    quantityGoal: quantityGoals[task.id],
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

private nonisolated extension AITaskWorkspaceSnapshot {
    static let comparisonLocale = Locale(identifier: "en_US_POSIX")

    static func canonicalCategories(
        _ categories: [AITaskWorkspaceCategory]
    ) -> [AITaskWorkspaceCategory] {
        categories.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder {
                return lhs.sortOrder < rhs.sortOrder
            }
            return stableTextAndIDOrder(
                lhs: lhs.title,
                lhsID: lhs.id,
                rhs: rhs.title,
                rhsID: rhs.id
            )
        }
    }

    static func canonicalTasks(
        _ tasks: [AITaskWorkspaceTask]
    ) -> [AITaskWorkspaceTask] {
        let deterministicallySeeded = tasks.sorted { lhs, rhs in
            stableTextAndIDOrder(
                lhs: lhs.title,
                lhsID: lhs.id,
                rhs: rhs.title,
                rhsID: rhs.id
            )
        }
        let taskByID = deterministicallySeeded.reduce(
            into: [UUID: AITaskWorkspaceTask]()
        ) { result, task in
            if result[task.id] == nil {
                result[task.id] = task
            }
        }
        let withPaths = deterministicallySeeded.map { task -> AITaskWorkspaceTask in
            var updated = task
            updated.path = fullPath(for: task, taskByID: taskByID)
            return updated
        }
        return withPaths.sorted { lhs, rhs in
            let lhsKey = normalizedComparisonKey(lhs.path)
            let rhsKey = normalizedComparisonKey(rhs.path)
            if lhsKey != rhsKey {
                return lhsKey < rhsKey
            }
            if lhs.path != rhs.path {
                return lhs.path < rhs.path
            }
            if lhs.sortOrder != rhs.sortOrder {
                return lhs.sortOrder < rhs.sortOrder
            }
            return lhs.id < rhs.id
        }
    }

    static func canonicalChecklistItems(
        _ checklistItems: [AITaskWorkspaceChecklistItem],
        tasks: [AITaskWorkspaceTask]
    ) -> [AITaskWorkspaceChecklistItem] {
        let taskRank = tasks.enumerated().reduce(into: [UUID: Int]()) {
            if $0[$1.element.id] == nil {
                $0[$1.element.id] = $1.offset
            }
        }
        return checklistItems.sorted { lhs, rhs in
            let lhsRank = taskRank[lhs.taskID] ?? .max
            let rhsRank = taskRank[rhs.taskID] ?? .max
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.sortOrder != rhs.sortOrder {
                return lhs.sortOrder < rhs.sortOrder
            }
            return stableTextAndIDOrder(
                lhs: lhs.title,
                lhsID: lhs.id,
                rhs: rhs.title,
                rhsID: rhs.id
            )
        }
    }

    static func fullPath(
        for task: AITaskWorkspaceTask,
        taskByID: [UUID: AITaskWorkspaceTask]
    ) -> String {
        var components: [String] = []
        var visited = Set<UUID>()
        var cursor: AITaskWorkspaceTask? = task

        while let current = cursor, visited.insert(current.id).inserted {
            components.append(current.title)
            cursor = current.parentID.flatMap { taskByID[$0] }
        }
        return components.reversed().joined(separator: " / ")
    }

    static func stableTextAndIDOrder(
        lhs: String,
        lhsID: UUID,
        rhs: String,
        rhsID: UUID
    ) -> Bool {
        let lhsKey = normalizedComparisonKey(lhs)
        let rhsKey = normalizedComparisonKey(rhs)
        if lhsKey != rhsKey {
            return lhsKey < rhsKey
        }
        if lhs != rhs {
            return lhs < rhs
        }
        return lhsID < rhsID
    }

    static func normalizedComparisonKey(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: comparisonLocale
        )
    }
}
