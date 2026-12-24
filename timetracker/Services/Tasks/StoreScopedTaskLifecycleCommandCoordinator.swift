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

            let subtreeIDs = TaskTreeService
                .descendantIDs(of: taskID, tasks: tasks)
                .union([taskID])
            guard try context.taskIDsWithActiveWork().isDisjoint(with: subtreeIDs) else {
                throw TaskLifecycleMutationError.activeWorkMustStop
            }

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
            guard task.deletedAt == nil, task.isArchivedForLifecycle else { return false }
            let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
            let repairPlan = TaskHierarchyRepairPlan(canonicalTasks: tasks)
            guard TaskTrackingAvailabilityService.hasArchivedAncestor(
                of: task,
                taskByID: taskByID,
                taskIDsToDisplayAsRoots: repairPlan.taskIDsToDisplayAsRoots
            ) == false else {
                throw TaskLifecycleMutationError.archivedAncestorMustRestoreFirst
            }

            try taskRepository.unarchiveTask(taskID: taskID)
            return true
        }
    }
}

extension StoreScopedTaskLifecycleCommandCoordinator {
    /// Returns the ID of the saved task.
    func save(
        draft: TaskEditorDraft,
        sanitizedTitle: String,
        now: Date = Date()
    ) throws -> UUID {
        // Authorization must reject a read-only store before any draft
        // validation work; the session re-checks it before taking the lock.
        try AppCloudSync.requireUserWritesAllowed()
        let preparedProgress = try TaskProgressDraftPersistencePolicy
            .prepare(
                quantityGoal: draft.quantityGoal,
                dailyRecurrence: draft.dailyRecurrence,
                confirmsQuantityProgressReset: draft.confirmsQuantityProgressReset
            )
        return try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context)
            let tasksBeforeSave = try taskRepository.allNodes()
            let existingTask: TaskNode?
            if let taskID = draft.taskID {
                guard let task = tasksBeforeSave.first(where: { $0.id == taskID }) else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                existingTask = task
            } else {
                existingTask = nil
            }

            try Self.validateDraft(
                draft,
                existingTask: existingTask,
                tasks: tasksBeforeSave,
                taskRepository: taskRepository,
                context: context
            )

            let sanitizedNotes = draft.notes.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let estimatedSeconds = TaskEstimatePolicy.seconds(fromMinutes: draft.estimatedMinutes)
            let dueAt = draft.hasDueDate ? draft.dueAt : nil
            let savedTaskID: UUID
            if let existingTaskID = draft.taskID {
                savedTaskID = existingTaskID
                try taskRepository.updateTask(
                    taskID: existingTaskID,
                    title: sanitizedTitle,
                    parentID: draft.parentID,
                    categoryID: draft.categoryID,
                    colorHex: draft.colorHex,
                    iconName: draft.iconName,
                    notes: sanitizedNotes,
                    estimatedSeconds: estimatedSeconds,
                    dueAt: dueAt,
                    existingNodes: tasksBeforeSave
                )
            } else {
                savedTaskID = try taskRepository.createTask(
                    title: sanitizedTitle,
                    parentID: draft.parentID,
                    categoryID: draft.categoryID,
                    colorHex: draft.colorHex,
                    iconName: draft.iconName,
                    notes: sanitizedNotes,
                    estimatedSeconds: estimatedSeconds,
                    dueAt: dueAt,
                    existingNodes: tasksBeforeSave
                ).id
            }
            try ChecklistDraftService().save(
                drafts: draft.checklistItems,
                taskID: savedTaskID,
                context: context,
                deviceID: DeviceIdentity.current
            )
            try TaskDraftProgressMutationService(
                context: context,
                deviceID: DeviceIdentity.current
            ).apply(
                preparedProgress,
                to: savedTaskID,
                now: now
            )

            return savedTaskID
        }
    }
}

extension StoreScopedTaskLifecycleCommandCoordinator {
    static func validateDraft(
        _ draft: TaskEditorDraft,
        existingTask: TaskNode?,
        tasks: [TaskNode],
        taskRepository: SwiftDataTaskRepository,
        context: ModelContext
    ) throws {
        if let existingTask {
            var current = try currentBaseline(of: existingTask, taskRepository: taskRepository, context: context)
            let deletesQuantityEntries = draft.quantityGoal == nil && draft.confirmsQuantityProgressReset
            if let baseline = draft.baseline, deletesQuantityEntries == false {
                // Amounts recorded meanwhile are no reason to refuse other edits.
                current.quantityEntryRevision = baseline.quantityEntryRevision
            }
            guard draft.baseline == current else { throw TaskLifecycleMutationError.staleDraft }
        }

        let parentIsChanging = existingTask?.parentID != draft.parentID
        if let existingTask, parentIsChanging,
           let blocker = TaskTrackingAvailabilityService
               .parentChangeBlocker(for: existingTask)
        {
            throw TaskLifecycleMutationError.parentChangeBlocked(blocker)
        }
        if let parentID = draft.parentID,
           parentIsChanging,
           TaskTrackingAvailabilityService
               .visibleTaskIDs(tasks: tasks)
               .contains(parentID) == false
        {
            throw TaskLifecycleMutationError.parentUnavailable
        }

        if draft.parentID == nil,
           let categoryID = draft.categoryID,
           try taskRepository.category(id: categoryID) == nil,
           try existingTask.flatMap({ try taskRepository.categoryID(forRootTaskID: $0.id) }) != categoryID
        {
            throw TaskLifecycleMutationError.staleDraft
        }
    }

    private static func currentBaseline(
        of task: TaskNode,
        taskRepository: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> TaskEditorDraftBaseline {
        let taskID = task.id
        let checklistItems = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID()
        let itemIDs = checklistItems.map(\.id)
        let visuals = try context.fetch(
            FetchDescriptor<ChecklistItemVisual>(predicate: #Predicate { itemIDs.contains($0.checklistItemID) })
        )
        let assignment = try taskRepository.categoryAssignments().logicalWinners(by: \.taskID)[taskID]
        return try TaskEditorDraftBaseline(
            task: task,
            categoryAssignment: assignment?.deletedAt == nil ? assignment : nil,
            checklistItems: checklistItems,
            visualByChecklistID: visuals
                .deduplicatedByID()
                .logicalWinners(by: \.checklistItemID)
                .filter { $0.value.deletedAt == nil },
            quantityGoal: taskRepository.taskQuantityGoals(taskIDs: [taskID]).first,
            recurrenceRule: taskRepository.taskRecurrenceRules(taskIDs: [taskID]).first,
            quantityEntries: taskRepository.taskQuantityEntries(taskIDs: [taskID])
        )
    }
}
