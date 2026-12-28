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

struct InboxManualRouteOutcome: Equatable {
    /// The new task, or the task whose checklist took the item.
    let taskID: UUID
    let isNewTask: Bool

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
            func createTask(parentID: UUID? = nil, categoryID: UUID? = nil) throws -> InboxManualRouteOutcome {
                let task = try Self.createTask(
                    from: item,
                    parentID: parentID,
                    categoryID: categoryID,
                    repository: repository
                )
                return InboxManualRouteOutcome(taskID: task.id, isNewTask: true)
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
                try insertChecklistItem(from: item, taskID: taskID, context: context)
                outcome = InboxManualRouteOutcome(taskID: taskID, isNewTask: false)
            }

            item.markDeleted(at: now, deviceID: DeviceIdentity.current)
            return outcome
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
    ) throws {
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
    }
}
