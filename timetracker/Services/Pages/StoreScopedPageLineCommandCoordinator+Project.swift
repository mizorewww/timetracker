import Foundation
import SwiftData

nonisolated enum ProjectPageMutationError: LocalizedError, Equatable {
    case cannotRemoveTaskWithContent

    var errorDescription: String? {
        switch self {
        case .cannotRemoveTaskWithContent:
            AppStrings.localized("project.error.cannotRemoveTaskWithContent")
        }
    }
}

extension StoreScopedPageLineCommandCoordinator {
    func saveProject(
        projectID: UUID,
        from old: [PageEditorLine],
        to new: [PageEditorLine],
        discarding: Set<UUID>
    ) throws -> (events: Set<StoreDomainEvent>, createdTaskIDs: Set<UUID>) {
        try session.withFreshMutationContext { context in
            let now = Date()
            let deviceID = DeviceIdentity.current
            let taskRepo = SwiftDataTaskRepository(context: context, deviceID: deviceID)
            var events: Set<StoreDomainEvent> = []
            var createdTaskIDs: Set<UUID> = []

            var allPageLinesByID = try context.fetch(
                FetchDescriptor<PageLine>(predicate: #Predicate { $0.projectID == projectID })
            ).latestByID()
            var allTasksByID = try context.fetch(FetchDescriptor<TaskNode>()).latestByID()
            var liveTasksByID = allTasksByID.filter { $0.value.deletedAt == nil }

            let initialVisibleIDs = TaskTrackingAvailabilityService.visibleTaskIDs(tasks: Array(liveTasksByID.values))
            guard initialVisibleIDs.contains(projectID) else {
                throw TaskLifecycleMutationError.parentUnavailable
            }

            let oldByID = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            let newByID = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) })

            // 1. Removed lines (present in `old`, absent in `new`).
            for oldLine in old where newByID[oldLine.id] == nil {
                if oldLine.kind == .task {
                    if let task = allTasksByID[oldLine.id], task.deletedAt == nil {
                        if try Self.hasProtectedContent(task, context: context) {
                            throw ProjectPageMutationError.cannotRemoveTaskWithContent
                        }
                        task.markDeleted(at: now, deviceID: deviceID)
                        liveTasksByID.removeValue(forKey: task.id)
                        events.insert(.tasksChanged)
                    }
                } else if let row = allPageLinesByID[oldLine.id], row.deletedAt == nil {
                    row.markDeleted(at: now, deviceID: deviceID)
                    events.insert(.pageLinesChanged)
                }
            }

            // 2. Discarded newly-created tasks reverted to blank by Undo while still focused.
            for taskID in discarding {
                let keptNonBlank = newByID[taskID].map { $0.kind == .task && !$0.isBlank } ?? false
                guard keptNonBlank == false,
                      let task = allTasksByID[taskID],
                      task.deletedAt == nil
                else { continue }
                if try Self.hasProtectedContent(task, context: context) {
                    throw ProjectPageMutationError.cannotRemoveTaskWithContent
                }
                task.markDeleted(at: now, deviceID: deviceID)
                liveTasksByID.removeValue(forKey: task.id)
                events.insert(.tasksChanged)
            }

            // 3. Upserts, updates, and kind conversions in tree order (parents before children).
            for line in new {
                let prev = oldByID[line.id]
                let needsTaskCreation = line.kind == .task && line.taskID == nil && !line.isBlank
                if let prev, prev.persistedFieldsEqual(line), needsTaskCreation == false {
                    continue
                }

                if line.kind == .task {
                    // Text/heading converted to task: tombstone its PageLine.
                    if let liveRow = allPageLinesByID[line.id], liveRow.deletedAt == nil {
                        liveRow.markDeleted(at: now, deviceID: deviceID)
                        events.insert(.pageLinesChanged)
                    }

                    let cleaned = UserText.singleLine(line.text)
                    guard cleaned.isEmpty == false else { continue }

                    let targetParentID = line.parentID ?? projectID

                    if let task = allTasksByID[line.id] {
                        // Only what was edited here is written, unless the line is new or back as a task.
                        let base = task.deletedAt == nil && prev?.kind == .task ? prev : nil
                        var changed = false

                        if task.deletedAt != nil {
                            let currentNodes = Array(liveTasksByID.values)
                            guard taskRepo.canReceiveSubtasks(targetParentID, in: currentNodes) else {
                                throw TaskRepositoryError.invalidMove
                            }
                            task.deletedAt = nil
                            liveTasksByID[task.id] = task
                            changed = true
                        }

                        if base.map({ UserText.singleLine($0.text) }) != cleaned, task.title != cleaned {
                            task.title = cleaned
                            changed = true
                        }

                        if base == nil || base?.parentID != line.parentID, task.parentID != targetParentID {
                            try SwiftDataTaskRepository.validateMove(task, to: targetParentID, in: Array(liveTasksByID.values))
                            task.parentID = targetParentID
                            changed = true
                        }

                        if base?.sortOrder != line.sortOrder, task.sortOrder != line.sortOrder {
                            task.sortOrder = line.sortOrder
                            changed = true
                        }

                        if changed {
                            task.markMutated(at: now, deviceID: deviceID)
                            events.insert(.tasksChanged)
                        }
                    } else {
                        let currentNodes = Array(liveTasksByID.values)
                        let created = try taskRepo.createTask(
                            proposedID: line.id,
                            title: cleaned,
                            parentID: targetParentID,
                            sortOrder: line.sortOrder,
                            existingNodes: currentNodes,
                            now: now
                        )
                        allTasksByID[created.id] = created
                        liveTasksByID[created.id] = created
                        createdTaskIDs.insert(created.id)
                        events.insert(.tasksChanged)
                    }
                } else {
                    // Task converted to text/heading: verify no protected content, then tombstone TaskNode.
                    if let liveTask = allTasksByID[line.id], liveTask.deletedAt == nil {
                        if try Self.hasProtectedContent(liveTask, context: context) {
                            throw ProjectPageMutationError.cannotRemoveTaskWithContent
                        }
                        liveTask.markDeleted(at: now, deviceID: deviceID)
                        liveTasksByID.removeValue(forKey: liveTask.id)
                        events.insert(.tasksChanged)
                    }

                    let text = UserText.typed(line.text)
                    if let row = allPageLinesByID[line.id] {
                        let base = row.deletedAt == nil ? prev : nil
                        var changed = false

                        if row.deletedAt != nil {
                            row.deletedAt = nil
                            changed = true
                        }
                        if row.projectID != projectID {
                            row.projectID = projectID
                            changed = true
                        }
                        if row.taskID != nil {
                            row.taskID = nil
                            changed = true
                        }

                        if base?.kind != line.kind, row.kind != line.kind {
                            row.kind = line.kind
                            changed = true
                        }

                        if base?.text != line.text, row.text != text {
                            row.text = text
                            changed = true
                        }

                        if base?.sortOrder != line.sortOrder, row.sortOrder != line.sortOrder {
                            row.sortOrder = line.sortOrder
                            changed = true
                        }

                        if changed {
                            row.markMutated(at: now, deviceID: deviceID)
                            events.insert(.pageLinesChanged)
                        }
                    } else {
                        let row = PageLine(
                            id: line.id,
                            dayKey: "",
                            kind: line.kind,
                            text: text,
                            sortOrder: line.sortOrder,
                            deviceID: deviceID
                        )
                        row.projectID = projectID
                        context.insert(row)
                        allPageLinesByID[row.id] = row
                        events.insert(.pageLinesChanged)
                    }
                }
            }

            return (events, createdTaskIDs)
        }
    }

    /// Whether removing the task would take more with it than what it was `created`
    /// with and the day line it is removed with.
    static func hasProtectedContent(
        _ task: TaskNode,
        besides lineID: UUID? = nil,
        created: TaskEditorDraft = TaskEditorDraft(parentID: nil),
        context: ModelContext
    ) throws -> Bool {
        try protectedContent(task, besides: lineID, created: created, context: context).isEmpty == false
    }

    static func protectedContent(
        _ task: TaskNode,
        besides lineID: UUID?,
        created: TaskEditorDraft,
        context: ModelContext
    ) throws -> [TaskContent] {
        let taskID = task.id
        func hasAny<Model: PersistentModel & PersistentUUIDModel>(
            _: Model.Type,
            where predicate: Predicate<Model>
        ) throws -> Bool {
            try context.fetch(FetchDescriptor<Model>(predicate: predicate))
                .visibleDeduplicatedByID()
                .isEmpty == false
        }
        func records(_ taskID: UUID) throws -> [TaskContent] {
            var content: [TaskContent] = []
            if try hasAny(TimeSegment.self, where: #Predicate { $0.taskID == taskID })
                || hasAny(TimeSession.self, where: #Predicate { $0.taskID == taskID })
                || hasAny(PomodoroRun.self, where: #Predicate { $0.taskID == taskID })
            { content.append(.records) }
            if try hasAny(TaskQuantityEntry.self, where: #Predicate { $0.taskID == taskID }) { content.append(.quantity) }
            if try hasAny(PageLine.self, where: #Predicate { $0.projectID == taskID }) { content.append(.page) }
            if try context.fetch(FetchDescriptor<PageLine>(predicate: #Predicate { $0.taskID == taskID }))
                .visibleDeduplicatedByID().contains(where: { $0.id != lineID })
            { content.append(.plans) }
            return content
        }
        let current = try StoreScopedTaskLifecycleCommandCoordinator.currentDraft(
            of: task, taskRepository: SwiftDataTaskRepository(context: context), context: context
        )
        var content = try records(taskID) + current.content(beyond: created)
        if try hasAny(TaskRecurrenceOccurrence.self, where: #Predicate { $0.generatedTaskID == taskID }) { content.append(.recurrence) }

        // A task that was created repeating has its first day already.
        let days = try created.recurrence == nil ? [] : Set(context.fetch(
            FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.templateTaskID == taskID })
        ).visibleDeduplicatedByID().map(\.generatedTaskID))
        let hasSubtasks = try context.fetch(FetchDescriptor<TaskNode>(predicate: #Predicate { $0.parentID == taskID }))
            .visibleDeduplicatedByID()
            .contains { child in
                let childID = child.id
                let isUntouchedDay = days.contains(childID) && TaskRecurrenceService.isUnedited(child, from: task)
                    && child.completedAt == nil && child.colorHex == task.colorHex && child.iconName == task.iconName
                return try !isUntouchedDay || !records(childID).isEmpty
                    || hasAny(ChecklistItem.self, where: #Predicate { $0.taskID == childID })
                    || hasAny(TaskNode.self, where: #Predicate { $0.parentID == childID })
            }
        return hasSubtasks ? content + [.subtasks] : content
    }
}
