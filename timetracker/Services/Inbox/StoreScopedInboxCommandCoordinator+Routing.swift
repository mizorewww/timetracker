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
    let inboxItemID: UUID
    /// The new task, or the task whose checklist took the item.
    let taskID: UUID
    var isNewTask = true
    let destinationEvent: StoreDomainEvent

    var events: Set<StoreDomainEvent> {
        [.inboxChanged(itemIDs: [inboxItemID]), destinationEvent]
    }
}

extension StoreScopedInboxCommandCoordinator {
    func route(
        baseline: InboxManualRouteBaseline,
        destination: InboxManualRouteDestination
    ) throws -> InboxManualRouteOutcome {
        try session.withFreshMutationContext { context in
            guard let item = try visibleItem(id: baseline.itemID, context: context),
                  item.suggestionRevisionID == baseline.revisionID,
                  item.isCompleted == false
            else { throw StoreScopedInboxMutationError.inboxChanged }
            return try move(item, to: destination, suggestion: nil, context: context)
        }
    }

    /// Creates the destination and removes the inbox item in one save.
    func move(
        _ item: InboxItem,
        to destination: InboxManualRouteDestination,
        suggestion: InboxSuggestion?,
        context: ModelContext
    ) throws -> InboxManualRouteOutcome {
        let now = nowProvider()
        let outcome: InboxManualRouteOutcome
        switch destination {
        case let .childTask(parentTaskID):
            let ancestorIDs = try requireTrackableTask(parentTaskID, context: context)
            let task = try SwiftDataTaskRepository(context: context, deviceID: deviceID).createTask(
                title: item.title,
                parentID: parentTaskID,
                colorHex: suggestion?.colorHex,
                iconName: suggestion?.iconName,
                notes: item.notes
            )
            outcome = InboxManualRouteOutcome(
                inboxItemID: item.id,
                taskID: task.id,
                destinationEvent: .taskChanged(
                    taskID: task.id, affectedAncestorIDs: ancestorIDs.union([parentTaskID])
                )
            )

        case let .category(categoryID):
            let repository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            guard try repository.category(id: categoryID) != nil else {
                throw StoreScopedInboxMutationError.categoryUnavailable
            }
            let task = try repository.createTask(
                title: item.title,
                parentID: nil,
                categoryID: categoryID,
                colorHex: suggestion?.colorHex,
                iconName: suggestion?.iconName,
                notes: item.notes
            )
            outcome = InboxManualRouteOutcome(
                inboxItemID: item.id,
                taskID: task.id,
                destinationEvent: .taskChanged(taskID: task.id, affectedAncestorIDs: [])
            )

        case let .checklist(taskID):
            let ancestorIDs = try requireTrackableTask(taskID, context: context)
            try insertChecklistItem(from: item, taskID: taskID, suggestion: suggestion, now: now, context: context)
            outcome = InboxManualRouteOutcome(
                inboxItemID: item.id,
                taskID: taskID,
                isNewTask: false,
                destinationEvent: .checklistChanged(taskID: taskID, affectedAncestorIDs: ancestorIDs)
            )
        }

        try tombstoneSuggestions(for: item, context: context, now: now)
        item.markDeleted(at: now, deviceID: deviceID)
        return outcome
    }

    func trackableTasks(
        context: ModelContext
    ) throws -> (trackableIDs: Set<UUID>, byID: [UUID: TaskNode]) {
        let tasks = try SwiftDataTaskRepository(context: context, deviceID: deviceID).allNodes()
        return (TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks), tasks.latestByID())
    }

    /// Returns the task's ancestors.
    private func requireTrackableTask(_ taskID: UUID, context: ModelContext) throws -> Set<UUID> {
        let tasks = try trackableTasks(context: context)
        guard tasks.trackableIDs.contains(taskID) else {
            throw StoreScopedInboxMutationError.taskUnavailable
        }
        return Set(StoreSelectionCoordinator.ancestorTaskIDs(for: taskID, taskByID: tasks.byID))
    }

    private func insertChecklistItem(
        from item: InboxItem,
        taskID: UUID,
        suggestion: InboxSuggestion?,
        now: Date,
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
            deviceID: deviceID
        )
        context.insert(checklistItem)
        context.insert(ChecklistItemVisual(
            checklistItemID: checklistItem.id,
            iconName: ChecklistVisualSanitizer.sanitizedIcon(suggestion?.iconName),
            colorHex: ChecklistVisualSanitizer.sanitizedColor(suggestion?.colorHex),
            suggestionTitleSnapshot: suggestion.map { _ in item.title },
            suggestionModelID: suggestion?.modelID,
            suggestionGeneratedAt: suggestion.map { _ in now },
            deviceID: deviceID
        ))
    }
}
