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
        editing _: UUID?,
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
                        if try hasProtectedContent(task, liveTasksByID: liveTasksByID, context: context) {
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
                if try hasProtectedContent(task, liveTasksByID: liveTasksByID, context: context) {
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
                        let wasDeleted = task.deletedAt != nil
                        var changed = false

                        if wasDeleted {
                            let currentNodes = Array(liveTasksByID.values)
                            guard taskRepo.canReceiveSubtasks(targetParentID, in: currentNodes) else {
                                throw TaskRepositoryError.invalidMove
                            }
                            task.deletedAt = nil
                            liveTasksByID[task.id] = task
                            changed = true
                        }

                        let titleEdited = wasDeleted || prev == nil || prev?.kind != .task
                            || UserText.singleLine(prev?.text ?? "") != cleaned
                        if titleEdited, task.title != cleaned {
                            task.title = cleaned
                            changed = true
                        }

                        let parentEdited = wasDeleted || prev == nil || prev?.kind != .task
                            || prev?.parentID != line.parentID
                        if parentEdited, task.parentID != targetParentID {
                            let currentNodes = Array(liveTasksByID.values)
                            guard taskRepo.canMove(nodeID: task.id, to: targetParentID, nodes: currentNodes) else {
                                throw TaskRepositoryError.invalidMove
                            }
                            task.parentID = targetParentID
                            changed = true
                        }

                        let orderEdited = wasDeleted || prev == nil || prev?.kind != .task
                            || prev?.sortOrder != line.sortOrder
                        if orderEdited, task.sortOrder != line.sortOrder {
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
                        if try hasProtectedContent(liveTask, liveTasksByID: liveTasksByID, context: context) {
                            throw ProjectPageMutationError.cannotRemoveTaskWithContent
                        }
                        liveTask.markDeleted(at: now, deviceID: deviceID)
                        liveTasksByID.removeValue(forKey: liveTask.id)
                        events.insert(.tasksChanged)
                    }

                    if let row = allPageLinesByID[line.id] {
                        let wasDeleted = row.deletedAt != nil
                        var changed = false

                        if wasDeleted {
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

                        let kindEdited = wasDeleted || prev == nil || prev?.kind != line.kind
                        if kindEdited, row.kind != line.kind {
                            row.kind = line.kind
                            changed = true
                        }

                        let textEdited = wasDeleted || prev == nil || prev?.text != line.text
                        if textEdited, row.text != line.text {
                            row.text = line.text
                            changed = true
                        }

                        let orderEdited = wasDeleted || prev == nil || prev?.sortOrder != line.sortOrder
                        if orderEdited, row.sortOrder != line.sortOrder {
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
                            text: line.text,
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

    private func hasProtectedContent(
        _ task: TaskNode,
        liveTasksByID: [UUID: TaskNode],
        context: ModelContext
    ) throws -> Bool {
        let taskID = task.id
        if UserText.note(task.notes) != nil { return true }
        if task.remindAt != nil || task.startDayKey != nil || task.dueAt != nil { return true }
        if liveTasksByID.values.contains(where: { $0.parentID == taskID }) { return true }

        let hasTime = try context.fetch(
            FetchDescriptor<TimeSegment>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID().isEmpty == false
        if hasTime { return true }

        let hasActivePomodoro = try context.fetch(
            FetchDescriptor<PomodoroRun>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID().contains(where: \.isOpen)
        if hasActivePomodoro { return true }

        let hasChecklist = try context.fetch(
            FetchDescriptor<ChecklistItem>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID().isEmpty == false
        if hasChecklist { return true }

        let hasQuantityGoal = try context.fetch(
            FetchDescriptor<TaskQuantityGoal>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID().isEmpty == false
        if hasQuantityGoal { return true }

        let hasQuantityEntries = try context.fetch(
            FetchDescriptor<TaskQuantityEntry>(predicate: #Predicate { $0.taskID == taskID })
        ).visibleDeduplicatedByID().isEmpty == false
        if hasQuantityEntries { return true }

        let hasRecurrenceRule = try context.fetch(
            FetchDescriptor<TaskRecurrenceRule>(predicate: #Predicate { $0.templateTaskID == taskID })
        ).visibleDeduplicatedByID().isEmpty == false
        if hasRecurrenceRule { return true }

        let isGenerated = try context.fetch(
            FetchDescriptor<TaskRecurrenceOccurrence>(predicate: #Predicate { $0.generatedTaskID == taskID })
        ).visibleDeduplicatedByID().isEmpty == false
        if isGenerated { return true }

        return false
    }
}
