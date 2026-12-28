import Foundation
import SwiftData

/// Captures a workspace snapshot and applies validated operations atomically.
/// Both cover every task, so they run off the main actor.
actor StoreScopedTaskWorkspaceCoordinator {
    private let session: StoreMutationSession

    init(session: StoreMutationSession) {
        self.session = session
    }

    func captureSnapshot() throws -> TaskWorkspaceSnapshot {
        try PerformanceSignpost.interval("Task workspace baseline capture") {
            try session.withLockedFreshContext(TaskWorkspaceSnapshot.init(context:))
        }
    }

    /// Applies every operation or none, and only to the baseline snapshot they
    /// were built from.
    func apply(
        _ operations: [TaskWorkspaceOperation],
        to baseline: TaskWorkspaceSnapshot
    ) async throws -> Set<StoreDomainEvent> {
        try await AppCloudSync.requireUserWritesAllowed()
        return try PerformanceSignpost.interval("Task workspace atomic apply") {
            try session.withLockedFreshContext { context in
                try context.performAtomicMutation(author: .localMutation) {
                    guard try TaskWorkspaceSnapshot(context: context) == baseline else {
                        throw TaskWorkspaceError.workspaceChanged
                    }
                    let archivedTaskIDs = operations.flatMap(\.archivedTaskIDs)
                    if archivedTaskIDs.isEmpty == false,
                       try context.taskIDsWithActiveWork().isDisjoint(with: archivedTaskIDs) == false
                    {
                        throw TaskWorkspaceError.activeWorkMustStop
                    }
                    for operation in operations {
                        try apply(operation, in: context)
                    }
                    return Set(operations.map(\.event))
                }
            }
        }
    }
}

private extension StoreScopedTaskWorkspaceCoordinator {
    func apply(_ operation: TaskWorkspaceOperation, in context: ModelContext) throws {
        let repository = SwiftDataTaskRepository(context: context)
        let checklist = ChecklistItemWriter(context: context, deviceID: DeviceIdentity.current, now: Date())
        switch operation {
        case let .createCategory(category):
            let created = try repository.createCategory(
                proposedID: category.id,
                title: category.title,
                colorHex: category.colorHex,
                iconName: category.iconName,
                includesInForecast: category.includesInForecast
            )
            created.sortOrder = category.sortOrder

        case let .updateCategory(_, after):
            try repository.updateCategory(
                categoryID: after.id,
                title: after.title,
                colorHex: after.colorHex,
                iconName: after.iconName,
                includesInForecast: after.includesInForecast
            )

        case let .createTask(task):
            let created = try repository.createTask(
                proposedID: task.id,
                title: task.title,
                parentID: task.parentID,
                categoryID: task.categoryID,
                colorHex: task.colorHex,
                iconName: task.iconName,
                notes: task.notes.nilIfEmpty,
                estimatedSeconds: task.estimatedMinutes.map { $0 * 60 },
                dueAt: task.dueAt
            )
            created.sortOrder = task.sortOrder
            try saveProgress(of: task, in: context)

        case let .updateTask(before, after):
            // The snapshot leaves out a parent or category that has not synced
            // yet, so what the update did not change is kept as stored. Only a
            // root task has a category, so choosing one gives up such a parent.
            let storedParentID = try repository.task(id: after.id)?.parentID
            let storedCategoryID = try repository.categoryID(forRootTaskID: after.id)
            let choosesCategory = after.categoryID != nil && after.categoryID != before.categoryID
            try repository.updateTask(
                taskID: after.id,
                title: after.title,
                parentID: after.parentID == before.parentID && choosesCategory == false
                    ? storedParentID : after.parentID,
                categoryID: after.categoryID == before.categoryID ? storedCategoryID : after.categoryID,
                colorHex: after.colorHex,
                iconName: after.iconName,
                notes: after.notes.nilIfEmpty,
                estimatedSeconds: after.estimatedMinutes.map { $0 * 60 },
                dueAt: after.dueAt
            )
            if before.quantityGoal != after.quantityGoal || before.dailyRecurrence != after.dailyRecurrence {
                try saveProgress(of: after, in: context)
            }

        case let .archiveTask(before, _, _):
            try repository.archiveTask(taskID: before.id)

        case let .restoreTask(before, _):
            try repository.unarchiveTask(taskID: before.id)

        case let .createChecklistItem(item):
            checklist.insert(item.values, id: item.id, taskID: item.taskID)

        case let .updateChecklistItem(_, after):
            let stored = try storedChecklistItem(after.id, in: context)
            checklist.update(stored.item, visual: stored.visual, to: after.values)
        }
    }

    func saveProgress(of task: TaskWorkspaceTask, in context: ModelContext) throws {
        let draft = try TaskProgressDraftPersistencePolicy.prepare(
            quantityGoal: task.quantityGoal,
            dailyRecurrence: task.dailyRecurrence
        )
        _ = try TaskDraftProgressMutationService(context: context, deviceID: DeviceIdentity.current)
            .apply(draft, to: task.id, now: Date())
    }

    func storedChecklistItem(
        _ id: UUID,
        in context: ModelContext
    ) throws -> (item: ChecklistItem, visual: ChecklistItemVisual?) {
        guard let item = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.id == id })
        ).visibleDeduplicatedByID().first else {
            throw TaskWorkspaceError.workspaceChanged
        }
        let visual = try context.fetch(
            FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { $0.checklistItemID == id })
        ).deduplicatedByID().logicalWinners(by: \.checklistItemID)[id]
        return (item, visual)
    }
}

private nonisolated extension TaskWorkspaceChecklistItem {
    var values: ChecklistItemWriter.Values {
        ChecklistItemWriter.Values(
            title: title,
            isCompleted: isCompleted,
            iconName: iconName,
            colorHex: colorHex,
            sortOrder: sortOrder
        )
    }
}

private nonisolated extension TaskWorkspaceOperation {
    var event: StoreDomainEvent {
        switch self {
        case .createCategory, .updateCategory, .createTask, .updateTask, .archiveTask, .restoreTask:
            .tasksChanged
        case .createChecklistItem, .updateChecklistItem:
            .checklistChanged
        }
    }

    var archivedTaskIDs: [UUID] {
        guard case let .archiveTask(before, _, affectedDescendantIDs) = self else { return [] }
        return [before.id] + affectedDescendantIDs
    }
}
