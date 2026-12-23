import Foundation
import SwiftData

/// Serializes local task availability changes with every timer admission for
/// the same SwiftData store. The canonical subtree and active work set are
/// fetched only after the shared timer lock is held.
@MainActor
struct StoreScopedTaskLifecycleCommandCoordinator {
    let session: StoreMutationSession
    let deviceID: String?

    init(
        session: StoreMutationSession,
        deviceID: String? = nil
    ) {
        self.session = session
        self.deviceID = deviceID
    }

    /// Returns whether the task was not archived before.
    func archive(taskID: UUID) throws -> Bool {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(
                context: context,
                deviceID: deviceID
            )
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
            let taskRepository = SwiftDataTaskRepository(
                context: context,
                deviceID: deviceID
            )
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
        try session.writeAuthorization.requireUserWritesAllowed()
        let preparedProgress = try TaskProgressDraftPersistencePolicy
            .prepare(
                quantityGoal: draft.quantityGoal,
                dailyRecurrence: draft.dailyRecurrence,
                confirmsQuantityProgressReset: draft.confirmsQuantityProgressReset
            )
        return try session.withFreshMutationContext { context in
            let resolvedDeviceID = deviceID ?? DeviceIdentity.current
            let taskRepository = SwiftDataTaskRepository(
                context: context,
                deviceID: resolvedDeviceID
            )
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
                deviceID: resolvedDeviceID
            )
            try TaskDraftProgressMutationService(
                context: context,
                deviceID: resolvedDeviceID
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
    static func quantityGoalMutationID(
        taskID: UUID,
        context: ModelContext
    ) throws -> UUID? {
        let requestedTaskID = taskID
        let rows = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(
                predicate: #Predicate { $0.taskID == requestedTaskID }
            )
        )
        let goal = rows.latestByID()[
            TaskProgressIdentity.quantityGoalID(taskID: taskID)
        ]
        return goal?.deletedAt == nil ? goal?.clientMutationID : nil
    }

    static func quantityEntryRevision(
        taskID: UUID,
        context: ModelContext
    ) throws -> UUID {
        let requestedTaskID = taskID
        let entries = try context.fetch(
            FetchDescriptor<TaskQuantityEntry>(
                predicate: #Predicate { $0.taskID == requestedTaskID }
            )
        )
        return TaskQuantityEntryRevision.value(
            taskID: taskID,
            entries: entries
        )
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
            guard let baseline = draft.baseline,
                  baseline.taskMutationID == existingTask.clientMutationID,
                  try baselineMatchesCurrentRelatedModels(
                      baseline,
                      taskID: existingTask.id,
                      quantityGoalDraft: draft.quantityGoal,
                      confirmsQuantityProgressReset: draft.confirmsQuantityProgressReset,
                      taskRepository: taskRepository,
                      context: context
                  )
            else {
                throw TaskLifecycleMutationError.staleDraft
            }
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

    private static func baselineMatchesCurrentRelatedModels(
        _ baseline: TaskEditorDraftBaseline,
        taskID: UUID,
        quantityGoalDraft: TaskQuantityGoalDraft?,
        confirmsQuantityProgressReset: Bool,
        taskRepository: SwiftDataTaskRepository,
        context: ModelContext
    ) throws -> Bool {
        let requestedTaskID = taskID
        let checklistItems = try context.fetch(
            FetchDescriptor<ChecklistItem>(
                predicate: #Predicate { $0.taskID == requestedTaskID }
            )
        ).visibleDeduplicatedByID()
        let checklistItemMutationIDs = checklistItems.reduce(
            into: [UUID: UUID]()
        ) {
            $0[$1.id] = $1.clientMutationID
        }
        guard checklistItemMutationIDs ==
            baseline.checklistItemMutationIDs
        else {
            return false
        }

        let checklistItemIDs = Array(checklistItemMutationIDs.keys)
        let visualMutationIDs: [UUID: UUID] = if checklistItemIDs.isEmpty {
            [:]
        } else {
            try context.fetch(
                FetchDescriptor<ChecklistItemVisual>(
                    predicate: #Predicate {
                        checklistItemIDs.contains($0.checklistItemID)
                    }
                )
            )
            .deduplicatedByID()
            .logicalWinnersByChecklistItemID()
            .reduce(into: [:]) { result, pair in
                guard pair.value.deletedAt == nil else { return }
                result[pair.key] = pair.value.clientMutationID
            }
        }
        guard visualMutationIDs ==
            baseline.checklistVisualMutationIDs
        else {
            return false
        }

        let categoryAssignment = try taskRepository
            .categoryAssignments()
            .logicalWinnersByTaskID()[taskID]
        let categoryAssignmentMutationID = categoryAssignment?.deletedAt == nil
            ? categoryAssignment?.clientMutationID
            : nil
        guard categoryAssignmentMutationID ==
            baseline.categoryAssignmentMutationID,
            try quantityGoalMutationID(
                taskID: taskID,
                context: context
            ) == baseline.quantityGoalMutationID
        else {
            return false
        }
        let willTombstoneEntries = baseline.quantityGoalMutationID != nil &&
            quantityGoalDraft == nil &&
            confirmsQuantityProgressReset
        if willTombstoneEntries {
            let currentRevision = try quantityEntryRevision(
                taskID: taskID,
                context: context
            )
            let baselineRevision = baseline.quantityEntryRevision ??
                TaskQuantityEntryRevision.value(
                    taskID: taskID,
                    entries: []
                )
            guard currentRevision == baselineRevision else {
                return false
            }
        }
        return try recurrenceRuleMutationID(
            taskID: taskID,
            context: context
        ) == baseline.recurrenceRuleMutationID
    }

    private static func recurrenceRuleMutationID(
        taskID: UUID,
        context: ModelContext
    ) throws -> UUID? {
        let requestedTaskID = taskID
        let rows = try context.fetch(
            FetchDescriptor<TaskRecurrenceRule>(
                predicate: #Predicate {
                    $0.templateTaskID == requestedTaskID
                }
            )
        )
        let rule = rows.latestByID()[
            TaskProgressIdentity.recurrenceRuleID(
                templateTaskID: taskID
            )
        ]
        return rule?.deletedAt == nil ? rule?.clientMutationID : nil
    }
}
