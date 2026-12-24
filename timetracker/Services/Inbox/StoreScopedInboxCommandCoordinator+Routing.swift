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
    /// Without a destination the item becomes a task outside all categories.
    func route(
        baseline: InboxManualRouteBaseline,
        destination: InboxManualRouteDestination?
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
        to destination: InboxManualRouteDestination?,
        suggestion: InboxSuggestion?,
        context: ModelContext
    ) throws -> InboxManualRouteOutcome {
        let now = Date()
        let repository = SwiftDataTaskRepository(context: context)
        func createTask(parentID: UUID? = nil, categoryID: UUID? = nil) throws -> InboxManualRouteOutcome {
            let task = try repository.createTask(
                title: item.title,
                parentID: parentID,
                categoryID: categoryID,
                colorHex: suggestion?.colorHex,
                iconName: suggestion?.iconName ?? TaskVisualPresentation.newTaskSymbolName,
                notes: item.notes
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
            try insertChecklistItem(from: item, taskID: taskID, suggestion: suggestion, now: now, context: context)
            outcome = InboxManualRouteOutcome(taskID: taskID, isNewTask: false)
        }

        try tombstoneSuggestions(for: item, context: context, now: now)
        item.markDeleted(at: now, deviceID: DeviceIdentity.current)
        return outcome
    }

    func trackableTaskIDs(context: ModelContext) throws -> Set<UUID> {
        let tasks = try SwiftDataTaskRepository(context: context).allNodes()
        return TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)
    }

    private func requireTrackableTask(_ taskID: UUID, context: ModelContext) throws {
        guard try trackableTaskIDs(context: context).contains(taskID) else {
            throw StoreScopedInboxMutationError.taskUnavailable
        }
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
            deviceID: DeviceIdentity.current
        )
        context.insert(checklistItem)
        context.insert(ChecklistItemVisual(
            checklistItemID: checklistItem.id,
            iconName: ChecklistVisualSanitizer.sanitizedIcon(suggestion?.iconName),
            colorHex: ChecklistVisualSanitizer.sanitizedColor(suggestion?.colorHex),
            suggestionTitleSnapshot: suggestion.map { _ in item.title },
            suggestionModelID: suggestion?.modelID,
            suggestionGeneratedAt: suggestion.map { _ in now },
            deviceID: DeviceIdentity.current
        ))
    }
}
