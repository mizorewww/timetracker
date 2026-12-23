import Foundation
import SwiftData

/// Reads the workspace an AI plan starts from, and applies the plan the user
/// reviewed. Both cover every task, so they run off the main actor.
actor StoreScopedAITaskWorkspaceCoordinator {
    private let session: StoreMutationSession
    private let deviceID: String

    @MainActor
    init(session: StoreMutationSession, deviceID: String = DeviceIdentity.current) {
        self.session = session
        self.deviceID = deviceID
    }

    func captureSnapshot() throws -> AITaskWorkspaceSnapshot {
        try PerformanceSignpost.interval("AI workspace baseline capture") {
            try session.withLockedFreshContext(AITaskWorkspaceSnapshot.init(context:))
        }
    }

    /// Applies every operation or none, and only to the workspace the plan was
    /// made from.
    func apply(
        _ operations: [AITaskWorkspaceOperation],
        to baseline: AITaskWorkspaceSnapshot
    ) async throws -> Set<StoreDomainEvent> {
        try await session.writeAuthorization.requireUserWritesAllowed()
        return try PerformanceSignpost.interval("AI workspace atomic apply") {
            try session.withLockedFreshContext { context in
                try context.performAtomicMutation(author: .localMutation) {
                    let changedItemIDs = Set(operations.compactMap(\.changedChecklistItemID))
                    guard try AITaskWorkspaceSnapshot(context: context)
                        .matches(baseline, changingItems: changedItemIDs)
                    else {
                        throw AITaskWorkspaceError.workspaceChanged
                    }
                    let archivedTaskIDs = operations.flatMap(\.archivedTaskIDs)
                    if archivedTaskIDs.isEmpty == false,
                       try context.taskIDsWithActiveWork().isDisjoint(with: archivedTaskIDs) == false
                    {
                        throw AITaskWorkspaceError.activeWorkMustStop
                    }
                    for operation in operations {
                        try apply(operation, in: context)
                    }
                    return Set(operations.compactMap(\.event))
                }
            }
        }
    }
}

private extension StoreScopedAITaskWorkspaceCoordinator {
    func apply(_ operation: AITaskWorkspaceOperation, in context: ModelContext) throws {
        let repository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
        let checklist = ChecklistItemWriter(context: context, deviceID: deviceID, now: Date())
        switch operation {
        case .useExistingCategory:
            return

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

        case let .deleteCategory(category, _):
            try repository.softDeleteCategory(categoryID: category.id)

        case let .createTask(task):
            let created = try repository.createTask(
                proposedID: task.id,
                title: task.title,
                parentID: task.parentID,
                categoryID: task.categoryID,
                colorHex: task.colorHex,
                iconName: task.iconName,
                notes: task.notes,
                estimatedSeconds: task.estimatedMinutes.map { $0 * 60 },
                dueAt: task.dueAt
            )
            created.sortOrder = task.sortOrder
            try saveProgress(of: task, in: context)

        case let .updateTask(before, after):
            // The snapshot leaves out a parent or category that has not synced
            // yet, so what the plan did not change is kept as stored. Only a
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
                notes: after.notes,
                estimatedSeconds: after.estimatedMinutes.map { $0 * 60 },
                dueAt: after.dueAt
            )
            if before.quantityGoal != after.quantityGoal || before.dailyRecurrence != after.dailyRecurrence {
                try saveProgress(of: after, in: context)
            }

        case let .archiveTask(before, _, _):
            try repository.archiveTask(taskID: before.id)

        case let .createChecklistItem(item):
            checklist.insert(item.values, id: item.id, taskID: item.taskID)

        case let .updateChecklistItem(_, after):
            let stored = try storedChecklistItem(after.id, in: context)
            checklist.update(stored.item, visual: stored.visual, to: after.values)

        case let .deleteChecklistItem(item):
            let stored = try storedChecklistItem(item.id, in: context)
            checklist.delete(stored.item, visual: stored.visual)
        }
    }

    func saveProgress(of task: AITaskWorkspaceTask, in context: ModelContext) throws {
        let draft = try TaskProgressDraftPersistencePolicy.prepare(
            quantityGoal: task.quantityGoal,
            dailyRecurrence: task.dailyRecurrence,
            confirmsQuantityProgressReset: true
        )
        _ = try TaskDraftProgressMutationService(context: context, deviceID: deviceID)
            .apply(draft, to: task.id, now: Date())
    }

    func storedChecklistItem(
        _ id: UUID,
        in context: ModelContext
    ) throws -> (item: ChecklistItem, visual: ChecklistItemVisual?) {
        guard let item = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.id == id })
        ).visibleDeduplicatedByID().first else {
            throw AITaskWorkspaceError.workspaceChanged
        }
        let visual = try context.fetch(
            FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { $0.checklistItemID == id })
        ).deduplicatedByID().logicalWinnersByChecklistItemID()[id]
        return (item, visual)
    }
}

private nonisolated extension AITaskWorkspaceChecklistItem {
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

private nonisolated extension AITaskWorkspaceOperation {
    var event: StoreDomainEvent? {
        switch self {
        case .useExistingCategory:
            nil
        case .createCategory, .updateCategory, .deleteCategory, .createTask, .updateTask, .archiveTask:
            .taskChanged(taskID: nil, affectedAncestorIDs: [])
        case .createChecklistItem, .updateChecklistItem, .deleteChecklistItem:
            .checklistChanged(taskID: nil, affectedAncestorIDs: [])
        }
    }

    var changedChecklistItemID: UUID? {
        guard case let .updateChecklistItem(before, _) = self else { return nil }
        return before.id
    }

    var archivedTaskIDs: [UUID] {
        guard case let .archiveTask(before, _, affectedDescendantIDs) = self else { return [] }
        return [before.id] + affectedDescendantIDs
    }
}
