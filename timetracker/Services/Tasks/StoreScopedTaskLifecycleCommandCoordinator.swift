import Foundation
import SwiftData

/// Serializes local task lifecycle changes with every timer admission for
/// the same SwiftData store. The canonical subtree and active work set are
/// fetched only after the shared store lock is held, and each transaction
/// captures `now` once.
@MainActor
struct StoreScopedTaskLifecycleCommandCoordinator {
    let session: StoreMutationSession

    /// Archives one or more tasks in a single transaction. Returns whether at
    /// least one task was not already archived.
    func archive(taskIDs: [UUID], now: Date = Date()) throws -> Bool {
        let uniqueIDs = Set(taskIDs)
        guard uniqueIDs.isEmpty == false else { return false }
        return try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let tasks = try taskRepository.allNodes()
            let indexes = TaskTreeService.indexes(tasks: tasks)
            let targets = try uniqueIDs.map { id -> TaskNode in
                guard let task = indexes.taskByID[id] else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                return task
            }
            let unarchived = targets.filter { $0.archivedAt == nil }
            guard unarchived.isEmpty == false else { return false }

            let branch = TaskTreeService.withDescendants(
                Set(unarchived.map(\.id)),
                childrenByParentID: indexes.childrenByParentID
            )
            guard try context.taskIDsWithActiveWork().isDisjoint(with: branch) else {
                throw TaskLifecycleMutationError.activeWorkMustStop
            }

            for task in unarchived {
                task.archivedAt = now
                task.markMutated(at: now, deviceID: DeviceIdentity.current)
            }
            return true
        }
    }

    /// Returns whether the task was archived before.
    func unarchive(taskID: UUID, now: Date = Date()) throws -> Bool {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let tasks = try taskRepository.allNodes()
            guard let task = tasks.first(where: { $0.id == taskID }) else {
                throw TaskLifecycleMutationError.taskNotFound
            }
            guard task.isArchivedForLifecycle else { return false }
            let ancestorIDs = TaskTreeService.ancestorIDs(of: taskID, parentIDs: TaskTreeService.parentIDs(of: tasks))
            guard tasks.contains(where: { ancestorIDs.contains($0.id) && $0.isArchivedForLifecycle }) == false else {
                throw TaskLifecycleMutationError.archivedAncestorMustRestoreFirst
            }

            try taskRepository.unarchiveTask(taskID: taskID, now: now)
            return true
        }
    }

    /// Completes or reopens one or more tasks in a single transaction without
    /// stopping timers or archiving them.
    func setCompleted(taskIDs: [UUID], isCompleted: Bool, now: Date = Date()) throws -> Bool {
        let uniqueIDs = Set(taskIDs)
        guard uniqueIDs.isEmpty == false else { return false }
        return try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let taskByID = try taskRepository.allNodes().latestByID()
            let targets = try uniqueIDs.map { id -> TaskNode in
                guard let task = taskByID[id] else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                return task
            }
            var changed = false
            for task in targets where task.isCompleted != isCompleted {
                task.completedAt = isCompleted ? now : nil
                task.markMutated(at: now, deviceID: DeviceIdentity.current)
                changed = true
            }
            return changed
        }
    }

    /// Marks or unmarks the latest generated occurrence of a repeating task as
    /// skipped.
    func setOccurrenceSkipped(taskID: UUID, isSkipped: Bool, now: Date = Date()) throws -> Bool {
        try session.withFreshMutationContext { context in
            try TaskRecurrenceService(context: context, deviceID: DeviceIdentity.current, now: now)
                .setOccurrenceSkipped(taskID: taskID, isSkipped: isSkipped)
        }
    }
}

extension StoreScopedTaskLifecycleCommandCoordinator {
    /// Applies the edits that lead from `stored` to `draft` to the task as it
    /// is now. Returns the ID of the saved task.
    func save(
        draft: TaskEditorDraft,
        from stored: TaskEditorDraft,
        now: Date = Date()
    ) throws -> UUID {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let tasks = try taskRepository.allNodes()
            var draft = draft.normalized(over: stored)
            let savedTaskID: UUID
            if let taskID = draft.taskID {
                guard let task = tasks.first(where: { $0.id == taskID }) else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                draft = try draft.rebased(
                    from: stored, onto: Self.currentDraft(of: task, taskRepository: taskRepository, context: context)
                )
                try Self.validateParent(draft.parentID, of: task, tasks: tasks)
                savedTaskID = taskID
                try taskRepository.updateTask(
                    taskID: taskID,
                    title: draft.title,
                    parentID: draft.parentID,
                    categoryID: draft.categoryID,
                    colorHex: draft.colorHex,
                    iconName: draft.iconName,
                    notes: draft.notes.nilIfEmpty,
                    estimatedSeconds: TaskEstimatePolicy.seconds(fromMinutes: draft.estimatedMinutes),
                    startDayKey: draft.startDayKey,
                    dueAt: draft.dueAt,
                    remindAt: draft.remindAt,
                    existingNodes: tasks,
                    now: now
                )
            } else {
                try Self.validateParent(draft.parentID, of: nil, tasks: tasks)
                savedTaskID = try taskRepository.createTask(
                    title: draft.title,
                    parentID: draft.parentID,
                    categoryID: draft.categoryID,
                    colorHex: draft.colorHex,
                    iconName: draft.iconName,
                    notes: draft.notes.nilIfEmpty,
                    estimatedSeconds: TaskEstimatePolicy.seconds(fromMinutes: draft.estimatedMinutes),
                    startDayKey: draft.startDayKey,
                    dueAt: draft.dueAt,
                    remindAt: draft.remindAt,
                    existingNodes: tasks,
                    now: now
                ).id
            }
            try ChecklistDraftService().save(
                drafts: draft.checklistItems,
                taskID: savedTaskID,
                context: context,
                deviceID: DeviceIdentity.current,
                now: now
            )
            try TaskDraftProgressMutationService(context: context, deviceID: DeviceIdentity.current).apply(
                TaskProgressDraftPersistencePolicy.prepare(
                    quantityGoal: draft.quantityGoal, recurrence: draft.recurrence
                ),
                to: savedTaskID,
                now: now
            )
            return savedTaskID
        }
    }

    private static func validateParent(_ parentID: UUID?, of task: TaskNode?, tasks: [TaskNode]) throws {
        guard parentID != task?.parentID else { return }
        if task?.isArchivedForLifecycle == true { throw TaskLifecycleMutationError.archivedCannotMove }
        if let parentID, TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks).contains(parentID) == false {
            throw TaskLifecycleMutationError.parentUnavailable
        }
    }

    private static func currentDraft(
        of task: TaskNode,
        taskRepository: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> TaskEditorDraft {
        let taskID = task.id
        let items = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID()
        let itemIDs = items.map(\.id)
        let visuals = try context.fetch(
            FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { itemIDs.contains($0.checklistItemID) })
        )
        var checklist = ChecklistStore()
        checklist.refresh(
            items: items,
            visualByItemID: visuals
                .deduplicatedByID()
                .logicalWinners(by: \.checklistItemID)
                .filter { $0.value.deletedAt == nil }
        )
        return try TaskEditorDraft(
            task: task,
            categoryID: taskRepository.categoryID(forRootTaskID: taskID),
            checklistItems: checklist.items(for: taskID),
            visualByChecklistID: checklist.visualByChecklistItemID,
            quantityGoal: taskRepository.taskQuantityGoals(taskID: taskID).first,
            recurrenceRule: taskRepository.taskRecurrenceRules(taskID: taskID).first
        )
    }
}
