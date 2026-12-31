import Foundation
import SwiftData

/// When lines and tasks were completed before a command changed that, so undo
/// writes back exactly the same.
nonisolated struct CompletionChange: Equatable, Sendable {
    var lines: [UUID: Date?] = [:]
    var tasks: [UUID: Date?] = [:]
    /// The days of repeating tasks that had to be generated for it.
    var generatedDays: Set<UUID> = []

    var events: Set<StoreDomainEvent> {
        Set([lines.isEmpty ? nil : .pageLinesChanged, tasks.isEmpty && generatedDays.isEmpty ? nil : .tasksChanged].compactMap(\.self))
    }
}

/// A saved draft: its task, and the day that ended if the task stopped repeating.
nonisolated struct SavedTask {
    let taskID: UUID
    let endedDay: EndedRecurrenceDay?
}

/// Serializes local task lifecycle changes with every timer admission for
/// the same SwiftData store. The canonical subtree and active work set are
/// fetched only after the shared store lock is held, and each transaction
/// captures `now` once.
@MainActor
struct StoreScopedTaskLifecycleCommandCoordinator {
    let session: StoreMutationSession

    /// Archives one or more tasks in a single transaction. Returns whether at
    /// least one task was not already archived.
    func archive(taskIDs: [UUID], archivedAt: Date? = nil, now: Date = Date()) throws -> Bool {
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

            try Self.validateArchive(taskIDs: Set(unarchived.map(\.id)), tasks: tasks, in: context)

            for task in unarchived {
                task.archivedAt = archivedAt ?? now
                task.markMutated(at: now, deviceID: DeviceIdentity.current)
            }
            return true
        }
    }

    /// Unarchives one or more tasks in a single transaction. Returns whether at
    /// least one task was archived before.
    func unarchive(taskIDs: [UUID], now: Date = Date()) throws -> Bool {
        let uniqueIDs = Set(taskIDs)
        guard uniqueIDs.isEmpty == false else { return false }
        return try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let tasks = try taskRepository.allNodes()
            let taskByID = tasks.latestByID()
            let targets = try uniqueIDs.map { id -> TaskNode in
                guard let task = taskByID[id] else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                return task
            }
            let archived = targets.filter(\.isArchivedForLifecycle)
            guard archived.isEmpty == false else { return false }

            let restoringIDs = Set(archived.map(\.id))
            for task in archived {
                try Self.validateUnarchive(taskID: task.id, tasks: tasks, restoringIDs: restoringIDs)
            }
            for task in archived {
                task.archivedAt = nil
                task.markMutated(at: now, deviceID: DeviceIdentity.current)
            }
            return true
        }
    }

    static func validateArchive(taskIDs: Set<UUID>, tasks: [TaskNode], in context: ModelContext) throws {
        let branch = TaskTreeService.withDescendants(
            taskIDs, childrenByParentID: TaskTreeService.indexes(tasks: tasks).childrenByParentID
        )
        guard try context.taskIDsWithActiveWork().isDisjoint(with: branch) else {
            throw TaskLifecycleMutationError.activeWorkMustStop
        }
    }

    static func validateUnarchive(taskID: UUID, tasks: [TaskNode], restoringIDs: Set<UUID> = []) throws {
        let ancestorIDs = TaskTreeService.ancestorIDs(of: taskID, parentIDs: TaskTreeService.parentIDs(of: tasks))
        guard tasks.contains(where: {
            ancestorIDs.contains($0.id) && $0.isArchivedForLifecycle && restoringIDs.contains($0.id) == false
        }) == false else {
            throw TaskLifecycleMutationError.archivedAncestorMustRestoreFirst
        }
    }

    /// Completes or reopens one or more tasks in a single transaction without
    /// stopping timers or archiving them.
    func setCompleted(
        taskIDs: [UUID],
        isCompleted: Bool,
        now: Date = Date()
    ) throws -> CompletionChange {
        try session.withFreshMutationContext { context in
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
            let recurrence = try taskRepository.recurrenceFacts()
            var change = CompletionChange()
            for id in Set(taskIDs) {
                try taskRepository.setCompletedAt(taskID: id, recurrence: recurrence, now: now, recordingIn: &change) {
                    isCompleted ? $0 ?? now : nil
                }
            }
            return change
        }
    }

    /// Writes back what `change` replaced, and returns what that replaced.
    func restoreCompletion(_ change: CompletionChange, now: Date = Date()) throws -> CompletionChange {
        try session.withFreshMutationContext { context in
            let deviceID = DeviceIdentity.current
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var replaced = CompletionChange()
            let lineIDs = Array(change.lines.keys)
            for line in try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { lineIDs.contains($0.id) }))
                .visibleDeduplicatedByID()
            {
                line.setCompletedAt(change.lines[line.id] ?? nil, now: now, deviceID: deviceID, recordingIn: &replaced)
            }
            let recurrence = try taskRepository.recurrenceFacts()
            for (id, completedAt) in change.tasks {
                // One that repeats may have been done before it did.
                let facts = recurrence.isRepeating(id) ? TaskRecurrenceFacts() : recurrence
                try taskRepository.setCompletedAt(taskID: id, recurrence: facts, now: now, recordingIn: &replaced) { _ in completedAt }
            }
            try TaskRecurrenceService(context: context, deviceID: deviceID, now: now).removeDays(change.generatedDays)
            replaced.generatedDays = change.generatedDays
            return replaced
        }
    }

    /// Soft-deletes one or more tasks and their entire subtrees with a single
    /// shared `deletedAt` timestamp, with the rules by which they repeat, without
    /// touching time records, checklists, or quantities. Rejects when any task in the subtrees has active work.
    /// Returns the shared `deletedAt` timestamp for `restoreDeleted`, or `nil`
    /// when `taskIDs` is empty.
    func delete(taskIDs: [UUID], now: Date = Date()) throws -> Date? {
        guard taskIDs.isEmpty == false else { return nil }
        return try session.withFreshMutationContext { try Self.delete(taskIDs: Set(taskIDs), now: now, in: $0) }
    }

    func undoCreation(of created: TaskEditorDraft, now: Date = Date()) throws -> Bool {
        try session.withFreshMutationContext { try Self.undoCreation(of: created, now: now, in: $0) }
    }

    /// Takes back creating a task and its day line `lineID`. Refuses unless the task is
    /// just as it was `created`. Its order does not count: moving others changes that too.
    static func undoCreation(of created: TaskEditorDraft, with lineID: UUID? = nil, now: Date, in context: ModelContext) throws -> Bool {
        let taskRepository = SwiftDataTaskRepository(context: context)
        guard let task = try created.taskID.flatMap(taskRepository.task(id:)), task.completedAt == nil, task.archivedAt == nil,
              try currentDraft(of: task, taskRepository: taskRepository, context: context).hasChanges(from: created) == false,
              try StoreScopedPageLineCommandCoordinator.hasProtectedContent(task, besides: lineID, created: created, context: context) == false
        else { return false }
        _ = try delete(taskIDs: [task.id], now: now, in: context)
        return true
    }

    static func delete(taskIDs: Set<UUID>, now: Date, in context: ModelContext) throws -> Date {
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: DeviceIdentity.current)
        let indexes = try TaskTreeService.indexes(tasks: taskRepository.allNodes())
        for id in taskIDs where indexes.taskByID[id] == nil {
            throw TaskLifecycleMutationError.taskNotFound
        }

        let branch = TaskTreeService.withDescendants(taskIDs, childrenByParentID: indexes.childrenByParentID)
        guard try context.taskIDsWithActiveWork().isDisjoint(with: branch) else {
            throw TaskLifecycleMutationError.activeWorkMustStop
        }

        // A repeating task takes its rule and its days along. Undo brings back what has the same date.
        let tasks: [any SoftDeletablePersistentUUIDModel] = branch.compactMap { indexes.taskByID[$0] }
        let targets = try tasks
            + context.fetch(FetchDescriptor<TaskRecurrenceRule>()).visibleDeduplicatedByID().filter { branch.contains($0.templateTaskID) }
            + context.fetch(FetchDescriptor<TaskRecurrenceOccurrence>()).visibleDeduplicatedByID().filter { branch.contains($0.templateTaskID) }
        let deletionTimestamp = PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: targets.map(\.updatedAt))
        for row in targets { row.markDeleted(at: deletionTimestamp, deviceID: DeviceIdentity.current) }
        return deletionTimestamp
    }

    /// Restores every task, rule and day whose LWW winner was soft-deleted at `deletedAt`.
    func restoreDeleted(deletedAt: Date, now: Date = Date()) throws -> Bool {
        try session.withFreshMutationContext { context in
            var targets: [any SoftDeletablePersistentUUIDModel] = []
            var observed: [Date] = []
            func collect<Row: PersistentModel & SoftDeletablePersistentUUIDModel>(_: Row.Type) throws {
                let rows = try context.fetch(FetchDescriptor<Row>())
                let deleted = rows.deduplicatedByID().filter { $0.deletedAt == deletedAt }
                let ids = Set(deleted.map(\.id))
                targets += deleted
                observed += rows.filter { ids.contains($0.id) }.map(\.updatedAt)
            }
            try collect(TaskNode.self)
            guard targets.isEmpty == false else { return false }
            try collect(TaskRecurrenceRule.self)
            try collect(TaskRecurrenceOccurrence.self)

            let restoreDate = PersistentLWWMutationDate.strictlyDominating(preferred: now, observed: observed)
            for row in targets {
                row.deletedAt = nil
                row.markMutated(at: restoreDate, deviceID: DeviceIdentity.current)
            }
            return true
        }
    }

    /// Moves one or more tasks to `destination` (appended at the end, or in
    /// `orderedDestinationIDs` order when provided), keeping their original
    /// relative order and moving only the topmost task whenever both an
    /// ancestor and its descendant are selected. Returns a single snapshot that
    /// `restoreMove(_:)` uses to undo the whole move and reorder at once.
    func move(
        taskIDs: [UUID],
        to destination: TaskMoveDestination,
        orderedDestinationIDs: [UUID]? = nil,
        now: Date = Date()
    ) throws -> TaskMoveUndoSnapshot {
        let selectedSet = Set(taskIDs)
        guard selectedSet.isEmpty == false else {
            return TaskMoveUndoSnapshot(entries: [])
        }
        return try session.withFreshMutationContext { context in
            let deviceID = DeviceIdentity.current
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let tasks = try taskRepository.allNodes()
            let indexes = TaskTreeService.indexes(tasks: tasks)
            let visibleTaskIDs = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)

            for id in selectedSet {
                guard let task = indexes.taskByID[id] else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                guard task.isArchivedForLifecycle == false, visibleTaskIDs.contains(id) else {
                    throw TaskLifecycleMutationError.archivedCannotMove
                }
            }

            let targetParentID: UUID?
            let targetCategoryID: UUID?
            switch destination {
            case let .parent(parentID):
                targetParentID = parentID
                targetCategoryID = nil
            case let .root(categoryID):
                if let categoryID, try taskRepository.category(id: categoryID) == nil {
                    throw TaskRepositoryError.categoryUnavailable
                }
                targetParentID = nil
                targetCategoryID = categoryID
            }

            let topLevelIDs = selectedSet.filter { id in
                TaskTreeService.ancestorIDs(of: id, parentIDs: indexes.parentIDs)
                    .contains(where: selectedSet.contains) == false
            }
            let orderedMovedTasks = indexes.tasksInTreeOrder.filter { topLevelIDs.contains($0.id) }

            for task in orderedMovedTasks {
                try SwiftDataTaskRepository.validateMove(task, to: targetParentID, visibleTaskIDs: visibleTaskIDs, parentIDs: indexes.parentIDs)
            }

            var last = try taskRepository.lastSortOrder(inProject: targetParentID, nodes: tasks)
            var undoEntries = try orderedMovedTasks.map { task in
                let entry = try TaskMoveUndoEntry(
                    taskID: task.id,
                    parentID: task.parentID,
                    sortOrder: task.sortOrder,
                    categoryID: task.parentID == nil ? taskRepository.categoryID(forRootTaskID: task.id) : nil
                )
                last = SortOrderPolicy.after(last)
                task.parentID = targetParentID
                task.sortOrder = last ?? 0
                task.markMutated(at: now, deviceID: deviceID)
                if entry.categoryID != targetCategoryID {
                    try taskRepository.setCategoryAssignment(
                        categoryID: targetCategoryID, forRootTaskID: task.id, now: now
                    )
                }
                return entry
            }

            if let orderedDestinationIDs {
                try Self.applyOrder(
                    orderedDestinationIDs,
                    in: destination,
                    tasks: tasks,
                    visibleTaskIDs: visibleTaskIDs,
                    repository: taskRepository,
                    now: now,
                    deviceID: deviceID,
                    recordingUndoInto: &undoEntries
                )
            }
            return TaskMoveUndoSnapshot(entries: undoEntries)
        }
    }

    /// Undoes a previous `move(taskIDs:to:)`, restoring parent, sortOrder and
    /// category assignment for every moved task in a single transaction.
    func restoreMove(_ snapshot: TaskMoveUndoSnapshot, now: Date = Date()) throws -> Bool {
        guard snapshot.isEmpty == false else { return false }
        return try session.withFreshMutationContext { context in
            let deviceID = DeviceIdentity.current
            let taskRepository = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            let tasks = try taskRepository.allNodes()
            let taskByID = tasks.latestByID()
            let visibleTaskIDs = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: tasks)

            var changed = false
            for entry in snapshot.entries {
                guard let task = taskByID[entry.taskID] else {
                    throw TaskLifecycleMutationError.taskNotFound
                }
                if task.parentID != entry.parentID {
                    // The tasks before it have moved already.
                    try SwiftDataTaskRepository.validateMove(
                        task, to: entry.parentID, visibleTaskIDs: visibleTaskIDs, parentIDs: TaskTreeService.parentIDs(of: tasks)
                    )
                }

                let currentCategoryID = try taskRepository.categoryID(forRootTaskID: entry.taskID)
                let targetCategoryID = entry.parentID == nil ? entry.categoryID : nil

                if task.parentID != entry.parentID || task.sortOrder != entry.sortOrder {
                    task.parentID = entry.parentID
                    task.sortOrder = entry.sortOrder
                    task.markMutated(at: now, deviceID: deviceID)
                    changed = true
                }
                if currentCategoryID != targetCategoryID {
                    try taskRepository.setCategoryAssignment(
                        categoryID: targetCategoryID,
                        forRootTaskID: entry.taskID,
                        now: now
                    )
                    changed = true
                }
            }
            return changed
        }
    }

    /// Gives the moved tasks the places they have in `orderedIDs`, which may leave
    /// out siblings that are not on screen. Those keep theirs, like all others.
    private static func applyOrder(
        _ orderedIDs: [UUID],
        in destination: TaskMoveDestination,
        tasks: [TaskNode],
        visibleTaskIDs: Set<UUID>,
        repository: SwiftDataTaskRepository,
        now: Date,
        deviceID: String,
        recordingUndoInto undoEntries: inout [TaskMoveUndoEntry]
    ) throws {
        let siblings: [TaskNode]
        let categoryID: UUID?
        switch destination {
        case let .root(catID):
            let liveCategoryIDs = try Set(repository.categories().map(\.id))
            let categoryByRootID = try repository.categoryAssignments().categoryIDByRootTaskID.filter { liveCategoryIDs.contains($0.value) }
            siblings = (TaskTreeService.indexes(tasks: tasks).childrenByParentID[nil] ?? [])
                .filter { visibleTaskIDs.contains($0.id) && categoryByRootID[$0.id] == catID }
            categoryID = catID
        case let .parent(parentID):
            siblings = (TaskTreeService.indexes(tasks: tasks).childrenByParentID[parentID] ?? [])
                .filter { visibleTaskIDs.contains($0.id) }
            categoryID = nil
        }
        let movedIDs = Set(undoEntries.map(\.taskID)), siblingByID = siblings.latestByID()
        var order = siblings.filter { movedIDs.contains($0.id) == false }
        var needsNumbers = false
        for (index, id) in orderedIDs.enumerated() {
            guard movedIDs.contains(id), let task = siblingByID[id] else { continue }
            let place = if index > 0 {
                order.firstIndex { $0.id == orderedIDs[index - 1] }.map { $0 + 1 }
            } else {
                order.firstIndex { orderedIDs.contains($0.id) }
            }
            let at = place ?? order.endIndex
            let lower = at > 0 ? order[at - 1].sortOrder : (order.first?.sortOrder ?? 0) - 2 * SortOrderPolicy.step
            let upper = at < order.endIndex ? order[at].sortOrder : lower + 2 * SortOrderPolicy.step
            task.sortOrder = (lower + upper) / 2
            needsNumbers = needsNumbers || task.sortOrder <= lower || task.sortOrder >= upper
            order.insert(task, at: at)
        }
        guard needsNumbers else { return }
        for (index, task) in order.enumerated() where task.sortOrder != SortOrderPolicy.position(index) {
            if movedIDs.contains(task.id) == false {
                undoEntries.append(TaskMoveUndoEntry(
                    taskID: task.id,
                    parentID: task.parentID,
                    sortOrder: task.sortOrder,
                    categoryID: categoryID
                ))
                task.markMutated(at: now, deviceID: deviceID)
            }
            task.sortOrder = SortOrderPolicy.position(index)
        }
    }

    /// Skips the day of `skip`, or takes that back. Returns whether the day is new.
    func setOccurrenceSkipped(
        _ skip: TaskOccurrenceSkip, to isSkipped: Bool, removesDay: Bool, now: Date = Date()
    ) throws -> (isChanged: Bool, isNewDay: Bool) {
        try session.withFreshMutationContext { context in
            try TaskRecurrenceService(context: context, deviceID: DeviceIdentity.current, now: now)
                .setOccurrenceSkipped(taskID: skip.taskID, on: skip.dayKey, isSkipped: isSkipped, removesDay: removesDay)
        }
    }
}

extension StoreScopedTaskLifecycleCommandCoordinator {
    /// Applies the edits that lead from `stored` to `draft` to the task as it
    /// is now. Undo passes the day that `draft` lets go on.
    func save(
        draft: TaskEditorDraft,
        from stored: TaskEditorDraft,
        restoringEntryIDs: Set<UUID> = [],
        restoringDay: EndedRecurrenceDay? = nil,
        now: Date = Date()
    ) throws -> SavedTask {
        try session.withFreshMutationContext { context in
            if let restoringDay {
                try TaskRecurrenceService(context: context, deviceID: DeviceIdentity.current, now: now).restoreLastDay(restoringDay)
            }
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
                savedTaskID = taskID
                try taskRepository.updateTask(
                    taskID: taskID,
                    title: draft.title,
                    parentID: draft.parentID,
                    categoryID: draft.categoryID,
                    colorHex: draft.colorHex.nilIfEmpty,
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
                savedTaskID = try taskRepository.createTask(
                    title: draft.title,
                    parentID: draft.parentID,
                    categoryID: draft.categoryID,
                    colorHex: draft.colorHex.nilIfEmpty,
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
            let endedDay = try TaskDraftProgressMutationService(context: context, deviceID: DeviceIdentity.current).apply(
                TaskProgressDraftPersistencePolicy.prepare(
                    quantityGoal: draft.quantityGoal, recurrence: draft.recurrence
                ),
                to: savedTaskID,
                restoringEntryIDs: restoringEntryIDs,
                now: now
            )
            return SavedTask(taskID: savedTaskID, endedDay: endedDay)
        }
    }

    static func currentDraft(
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
