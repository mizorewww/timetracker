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
    let isNewTask: Bool
    /// The checklist item created when `isNewTask == false`.
    let checklistItemID: UUID?

    init(taskID: UUID, isNewTask: Bool, checklistItemID: UUID? = nil) {
        self.taskID = taskID
        self.isNewTask = isNewTask
        self.checklistItemID = checklistItemID
    }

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
                let checklistItemID = try insertChecklistItem(from: item, taskID: taskID, context: context)
                outcome = InboxManualRouteOutcome(taskID: taskID, isNewTask: false, checklistItemID: checklistItemID)
            }

            item.markDeleted(at: now, deviceID: DeviceIdentity.current)
            return outcome
        }
    }

    /// Removes the created task or checklist item and restores the original
    /// inbox item in one transaction. Refuses when a created task already has
    /// time records, subtasks, notes, checklist items, quantities, or page lines.
    func undoRoute(itemID: UUID, outcome: InboxManualRouteOutcome) throws {
        try session.withFreshMutationContext { context in
            guard let item = try latestItem(id: itemID, context: context),
                  item.deletedAt != nil
            else { throw StoreScopedInboxMutationError.inboxChanged }

            let now = Date()
            let deviceID = DeviceIdentity.current

            if outcome.isNewTask {
                let targetTaskID = outcome.taskID
                let repository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
                guard let task = try repository.task(id: targetTaskID) else {
                    throw StoreScopedInboxMutationError.undoRouteUnavailable
                }
                let hasWork = try UserText.note(task.notes) != UserText.note(item.notes)
                    || Self.hasWork(taskID: targetTaskID, context: context)
                if hasWork {
                    throw StoreScopedInboxMutationError.undoRouteUnavailable
                }

                try repository.setCategoryAssignment(categoryID: nil, forRootTaskID: targetTaskID)
                task.markDeleted(at: now, deviceID: deviceID)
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

    /// Whether anything besides its own fields and day lines belongs to the task,
    /// so removing it would take that away as well.
    static func hasWork(taskID: UUID, context: ModelContext) throws -> Bool {
        func hasAny<Model: PersistentModel & PersistentUUIDModel>(
            _: Model.Type,
            where predicate: Predicate<Model>
        ) throws -> Bool {
            try context.fetch(FetchDescriptor<Model>(predicate: predicate))
                .visibleDeduplicatedByID()
                .isEmpty == false
        }
        return try hasAny(TimeSegment.self, where: #Predicate { $0.taskID == taskID })
            || hasAny(TimeSession.self, where: #Predicate { $0.taskID == taskID })
            || hasAny(PomodoroRun.self, where: #Predicate { $0.taskID == taskID })
            || hasAny(TaskNode.self, where: #Predicate { $0.parentID == taskID })
            || hasAny(ChecklistItem.self, where: #Predicate { $0.taskID == taskID })
            || hasAny(TaskQuantityGoal.self, where: #Predicate { $0.taskID == taskID })
            || hasAny(TaskQuantityEntry.self, where: #Predicate { $0.taskID == taskID })
            || hasAny(TaskRecurrenceRule.self, where: #Predicate { $0.templateTaskID == taskID })
            || hasAny(TaskRecurrenceOccurrence.self, where: #Predicate { $0.generatedTaskID == taskID })
            || hasAny(PageLine.self, where: #Predicate { $0.projectID == taskID })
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
