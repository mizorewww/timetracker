import Foundation
import SwiftData

/// Serializes local task availability changes with every timer admission for
/// the same SwiftData store. The canonical subtree and active work set are
/// fetched only after the shared timer lock is held.
@MainActor
struct StoreScopedTaskLifecycleCommandCoordinator {
    let session: StoreMutationSession

    /// Returns whether the task was not archived before.
    func archive(taskID: UUID) throws -> Bool {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context)
            let tasks = try taskRepository.allNodes()
            guard let task = tasks.first(where: { $0.id == taskID }) else {
                throw TaskLifecycleMutationError.taskNotFound
            }

            guard task.archivedAt == nil else { return false }
            try Self.validateArchive(taskID: taskID, tasks: tasks, in: context)
            try taskRepository.archiveTask(taskID: taskID)
            return true
        }
    }

    /// Returns whether the task was archived before.
    func unarchive(taskID: UUID) throws -> Bool {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context)
            let tasks = try taskRepository.allNodes()
            guard let task = tasks.first(where: { $0.id == taskID }) else {
                throw TaskLifecycleMutationError.taskNotFound
            }
            guard task.isArchivedForLifecycle else { return false }
            try Self.validateUnarchive(taskID: taskID, tasks: tasks)
            try taskRepository.unarchiveTask(taskID: taskID)
            return true
        }
    }

    static func validateArchive(taskID: UUID, tasks: [TaskNode], in context: ModelContext) throws {
        let branch = TaskTreeService.withDescendants(
            [taskID], childrenByParentID: TaskTreeService.indexes(tasks: tasks).childrenByParentID
        )
        guard try context.taskIDsWithActiveWork().isDisjoint(with: branch) else {
            throw TaskLifecycleMutationError.activeWorkMustStop
        }
    }

    static func validateUnarchive(taskID: UUID, tasks: [TaskNode]) throws {
        let ancestorIDs = TaskTreeService.ancestorIDs(of: taskID, parentIDs: TaskTreeService.parentIDs(of: tasks))
        guard tasks.contains(where: { ancestorIDs.contains($0.id) && $0.isArchivedForLifecycle }) == false else {
            throw TaskLifecycleMutationError.archivedAncestorMustRestoreFirst
        }
    }

    /// Completes or reopens a task without archiving or deleting it.
    func setCompleted(taskID: UUID, isCompleted: Bool) throws -> Bool {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context)
            guard try taskRepository.task(id: taskID) != nil else {
                throw TaskLifecycleMutationError.taskNotFound
            }
            return try taskRepository.setTaskCompleted(taskID: taskID, isCompleted: isCompleted)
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
            let taskRepository = SwiftDataTaskRepository(context: context)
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
                    dueAt: draft.dueAt,
                    existingNodes: tasks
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
                    dueAt: draft.dueAt,
                    existingNodes: tasks
                ).id
            }
            try ChecklistDraftService().save(
                drafts: draft.checklistItems,
                taskID: savedTaskID,
                context: context,
                deviceID: DeviceIdentity.current
            )
            try TaskDraftProgressMutationService(context: context, deviceID: DeviceIdentity.current).apply(
                TaskProgressDraftPersistencePolicy.prepare(
                    quantityGoal: draft.quantityGoal, dailyRecurrence: draft.dailyRecurrence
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
