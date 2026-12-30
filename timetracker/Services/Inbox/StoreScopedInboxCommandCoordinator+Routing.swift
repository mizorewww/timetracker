import Foundation
import SwiftData

/// The item a person chose a destination for. A renamed item no longer matches.
struct InboxManualRouteBaseline: Equatable {
    let itemID: UUID
    let revisionID: UUID

    init(item: InboxItem) {
        itemID = item.id
        revisionID = item.suggestionRevisionID
    }
}

nonisolated enum InboxManualRouteDestination: Equatable, Sendable {
    case childTask(parentTaskID: UUID)
    case category(categoryID: UUID)
    case checklist(taskID: UUID)
}

nonisolated struct InboxManualRouteOutcome: Equatable, Sendable {
    /// The new task, or the task whose checklist took the item.
    let taskID: UUID
    /// The new task as it was created, or nil when the item went into a checklist.
    var created: TaskEditorDraft?
    var checklistItemID: UUID?

    var isNewTask: Bool { created != nil }

    var events: Set<StoreDomainEvent> {
        [.inboxChanged, isNewTask ? .tasksChanged : .checklistChanged]
    }
}

extension StoreScopedInboxCommandCoordinator {
    /// Shared task creation for turning an inbox item into a task (used both by
    /// manual Inbox routing and scheduling an inbox item onto the day timeline).
    nonisolated static func createTask(
        from item: InboxItem,
        proposedTaskID: UUID = UUID(),
        titleOverride: String? = nil,
        parentID: UUID? = nil,
        categoryID: UUID? = nil,
        repository: SwiftDataTaskRepository
    ) throws -> TaskNode {
        try repository.createTask(
            proposedID: proposedTaskID,
            title: titleOverride ?? item.title,
            parentID: parentID,
            categoryID: categoryID,
            colorHex: nil,
            iconName: TaskVisualPresentation.newTaskSymbolName,
            notes: item.notes
        )
    }

    /// Creates the destination and removes the inbox item in one save. Without
    /// a destination the item becomes a task outside all categories.
    func route(
        baseline: InboxManualRouteBaseline,
        destination: InboxManualRouteDestination?
    ) throws -> InboxManualRouteOutcome {
        try session.withFreshMutationContext { context in
            guard let item = try visibleItem(id: baseline.itemID, context: context),
                  item.suggestionRevisionID == baseline.revisionID,
                  item.isCompleted == false
            else { throw StoreScopedInboxMutationError.inboxChanged }

            let now = Date()
            let repository = SwiftDataTaskRepository(context: context)
            @MainActor func createTask(parentID: UUID? = nil, categoryID: UUID? = nil) throws -> InboxManualRouteOutcome {
                let task = try Self.createTask(
                    from: item,
                    parentID: parentID,
                    categoryID: categoryID,
                    repository: repository
                )
                return try InboxManualRouteOutcome(taskID: task.id, created: StoreScopedTaskLifecycleCommandCoordinator.currentDraft(
                    of: task, taskRepository: repository, context: context
                ))
            }
            let outcome: InboxManualRouteOutcome
            switch destination {
            case let .childTask(parentTaskID):
                try requireTrackableTask(parentTaskID, context: context)
                outcome = try createTask(parentID: parentTaskID)

            case let .category(categoryID):
                guard try repository.category(id: categoryID) != nil else {
                    throw StoreScopedInboxMutationError.categoryUnavailable
                }
                outcome = try createTask(categoryID: categoryID)

            case nil:
                outcome = try createTask()

            case let .checklist(taskID):
                try requireTrackableTask(taskID, context: context)
                let checklistItemID = try insertChecklistItem(from: item, taskID: taskID, context: context)
                outcome = InboxManualRouteOutcome(taskID: taskID, checklistItemID: checklistItemID)
            }

            item.markDeleted(at: now, deviceID: DeviceIdentity.current)
            return outcome
        }
    }

    /// Removes the created task or checklist item and restores the original
    /// inbox item in one transaction. Refuses when the created task was
    /// changed since.
    func undoRoute(itemID: UUID, outcome: InboxManualRouteOutcome) throws {
        try session.withFreshMutationContext { context in
            guard let item = try latestItem(id: itemID, context: context),
                  item.deletedAt != nil
            else { throw StoreScopedInboxMutationError.inboxChanged }

            let now = Date()
            let deviceID = DeviceIdentity.current

            if let created = outcome.created {
                guard try StoreScopedTaskLifecycleCommandCoordinator.undoCreation(of: created, now: now, in: context) else {
                    throw StoreScopedInboxMutationError.undoRouteUnavailable
                }
            } else {
                guard let checklistItemID = outcome.checklistItemID, let checklistItem = try context.fetch(
                    FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.id == checklistItemID })
                ).visibleDeduplicatedByID().first else {
                    throw StoreScopedInboxMutationError.undoRouteUnavailable
                }
                let visual = try context.fetch(
                    FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { $0.checklistItemID == checklistItemID })
                ).visibleDeduplicatedByID().first
                ChecklistItemWriter(context: context, deviceID: deviceID, now: now)
                    .delete(checklistItem, visual: visual)
            }

            item.deletedAt = nil
            item.markMutated(at: now, deviceID: deviceID)
        }
    }

    private func requireTrackableTask(_ taskID: UUID, context: ModelContext) throws {
        let tasks = try SwiftDataTaskRepository(context: context).allNodes()
        guard TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks).contains(taskID) else {
            throw StoreScopedInboxMutationError.taskUnavailable
        }
    }

    private func insertChecklistItem(
        from item: InboxItem,
        taskID: UUID,
        context: ModelContext
    ) throws -> UUID {
        let existingItems = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID()
        let checklistItem = ChecklistItem(
            taskID: taskID,
            title: item.title,
            isCompleted: false,
            sortOrder: SortOrderPolicy.after(existingItems.map(\.sortOrder).max()),
            deviceID: DeviceIdentity.current
        )
        context.insert(checklistItem)
        context.insert(ChecklistItemVisual(
            checklistItemID: checklistItem.id,
            iconName: ChecklistVisualSanitizer.defaultIcon,
            colorHex: ChecklistVisualSanitizer.defaultColor,
            deviceID: DeviceIdentity.current
        ))
        return checklistItem.id
    }
}
